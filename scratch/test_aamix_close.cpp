// Closing the audio mixer (src/wire/AAMix.cpp) must wait for its thread to end.  A slow
// Outbound used to outlive the mixer's memory.  Stand-ins for the WDSP resampler, so
// no WDSP is needed.  macOS only.
//
// Each case runs in its own process: a mixer that closes too early may crash it.
#include "wire/AAMix.h"
#include "wire/wdspcalls.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <iterator>
#include <mutex>
#include <thread>
#include <pthread.h>
#include <set>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static std::atomic<bool> gNoThreads{false};
static std::atomic<int>  gRefused{0};

// Lets a case make the mixer's thread fail to start.
extern "C" int pthread_create(pthread_t *t, const pthread_attr_t *attr, void *(*fn)(void *), void *arg) {
    if (gNoThreads) { ++gRefused; return EAGAIN; }
    static auto real = reinterpret_cast<decltype(&pthread_create)>(dlsym(RTLD_NEXT, "pthread_create"));
    return real(t, attr, fn, arg);
}

namespace lyra::wire {
static RESAMPLE makeRs(int run, int size, double *in, double *out, int, int, double, int, double) {
    auto *r = static_cast<RESAMPLE>(calloc(1, sizeof(resample)));
    r->run = run; r->size = size; r->in = in; r->out = out;
    return r;
}
RESAMPLE (*create_resample)(int, int, double *, double *, int, int, double, int, double) = makeRs;
void (*destroy_resample)(RESAMPLE) = [](RESAMPLE a) { free(a); };
void (*flush_resample)(RESAMPLE) = [](RESAMPLE) {};
int (*xresample)(RESAMPLE) = [](RESAMPLE) { return 0; };
}  // namespace lyra::wire

using namespace lyra::wire;
using Clock = std::chrono::steady_clock;

namespace {
constexpr int kFrames = 64;
std::atomic<bool> gHold{false}, gHeld{false};
std::atomic<int> gInside{0}, gCalls{0};
std::mutex gIdsMtx;
std::set<pthread_t> gIds;
double gSeen = 0;
int gFails = 0;

void outbound(int, int n, double *buff) {
    ++gInside;
    ++gCalls;
    { std::lock_guard<std::mutex> lk(gIdsMtx); gIds.insert(pthread_self()); }
    while (gHold) { gHeld = true; usleep(200); }                             // one slow block
    for (int i = 0; i < 2 * n; ++i) gSeen += buff[i];                        // freed by an early close
    --gInside;
}

AAMIX make(bool active) {
    int rates[1] = {48000};
    return static_cast<AAMIX>(create_aamix(-1, 0, kFrames, kFrames, 1, active ? 1 : 0, 1, 1.0, 4096, rates,
                                           48000, outbound, 0.0, 0.0, 0.0, 0.0));
}
void feed(AAMIX a) {
    static double in[2 * kFrames];
    xMixAudio(a, 0, 0, in);
}
int msSince(Clock::time_point t) {
    return int(std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - t).count());
}
void check(bool ok, const char *what) {
    printf("  %s: %s\n", ok ? "ok" : "FAIL", what);
    fflush(stdout);
    if (!ok) ++gFails;
}
// Feeds one block and returns once Outbound holds the mixer's thread, until gHold is cleared.
void holdOutbound(AAMIX a) {
    gHeld = false;
    gHold = true;
    feed(a);
    while (!gHeld) usleep(200);
}
// Closes while Outbound is held, and lets go of it 200 ms later.
template <class Close> void closeWhileHeld(AAMIX a, Close close) {
    holdOutbound(a);
    std::thread later([] { usleep(200000); gHold = false; });
    close();
    const bool ended = gInside == 0;
    later.join();
    check(ended, "the close returns after the slow Outbound");
}

void slowDestroy() {
    AAMIX a = make(true);
    closeWhileHeld(a, [a] { destroy_aamix(a, -1); });
    usleep(300000);                                                          // a late thread shows itself
}
void slowClose() {
    AAMIX a = make(true);
    closeWhileHeld(a, [a] { SetAAudioMixState(a, -1, 0, 0); });
    while (gInside) usleep(200);
    usleep(20000);
    destroy_aamix(a, -1);
}
void slowReopen() {
    AAMIX a = make(true);
    closeWhileHeld(a, [a] { SetAAudioRingInsize(a, -1, kFrames); });         // closes and opens
    while (gInside) usleep(200);
    { std::lock_guard<std::mutex> lk(gIdsMtx); gIds.clear(); }
    const int before = gCalls;
    for (int i = 0; i < 200; ++i) { feed(a); usleep(1000); }
    std::size_t threads;
    { std::lock_guard<std::mutex> lk(gIdsMtx); threads = gIds.size(); }
    check(gCalls > before, "audio flows after a re-open");
    check(threads == 1, "one mixer thread after a re-open");
    destroy_aamix(a, -1);
    usleep(20000);
}
void noThread() {
    AAMIX a = make(false);
    auto t = Clock::now();
    destroy_aamix(a, -1);
    check(msSince(t) < 500, "a mixer with no active input closes at once");
    gNoThreads = true;
    a = make(true);
    gNoThreads = false;
    check(gRefused == 1, "the thread did not start");
    t = Clock::now();
    destroy_aamix(a, -1);
    check(msSince(t) < 500, "a mixer whose thread never started closes at once");
}
void idleRounds() {
    for (int i = 0; i < 300; ++i) {
        AAMIX a = make(true);
        for (int k = i % 4; k > 0; --k) feed(a);
        destroy_aamix(a, -1);
    }
    check(true, "300 quick closes, idle or just fed, neither hang nor crash");
}
// A stuck Outbound must not hang the closer, nor lose the memory it still uses.
void stuck() {
    AAMIX a = make(true);
    holdOutbound(a);
    const auto t = Clock::now();
    destroy_aamix(a, -1);
    const int ms = msSince(t);
    check(ms >= 1000 && gInside == 1, "destroy gives up on a stuck Outbound");
    gHold = false;
    while (gInside) usleep(1000);                                            // reads its buffer: ASan checks it
    usleep(50000);
}

struct Case { const char *name; void (*run)(); };
constexpr Case kCases[] = {
    {"slow-destroy", slowDestroy}, {"slow-close", slowClose}, {"slow-reopen", slowReopen},
    {"no-thread", noThread},       {"idle-rounds", idleRounds}, {"stuck", stuck},
};
}  // namespace

int main(int argc, char **argv) {
    if (argc == 2) {
        alarm(60);                                                           // a hang fails too
        for (const Case &c : kCases)
            if (!strcmp(c.name, argv[1])) { c.run(); return gFails ? 1 : 0; }
        return 2;
    }
    int bad = 0;
    for (const Case &c : kCases) {
        printf("%s\n", c.name);
        fflush(stdout);
        char *args[] = {argv[0], const_cast<char *>(c.name), nullptr};
        pid_t pid = 0;
        int st = -1;
        if (posix_spawn(&pid, argv[0], nullptr, nullptr, args, environ) == 0) waitpid(pid, &st, 0);
        if (st == 0) continue;
        ++bad;
        if (WIFSIGNALED(st)) printf("  FAIL: ended by signal %d (%s)\n", WTERMSIG(st), strsignal(WTERMSIG(st)));
        fflush(stdout);
    }
    printf("%s: %d of %zu cases failed\n", bad ? "FAIL" : "PASS", bad, std::size(kCases));
    return bad ? 1 : 0;
}
