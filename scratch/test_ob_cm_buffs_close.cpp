// Closing a ring buffer (src/wire/ObBuffs.cpp, CmBuffs.cpp) must wait for its thread to
// end, and for a producer that is inside it.  Both used to go on in freed memory.
// macOS only.  See cm_standins.h for what stands in for WDSP.
#include "cm_standins.h"
#include "wire/CmBuffs.h"
#include "wire/ObBuffs.h"

#include <atomic>
#include <cerrno>
#include <dlfcn.h>
#include <mutex>
#include <pthread.h>
#include <set>
#include <thread>

using namespace lyra::wire;
using namespace standins;

namespace {
constexpr int kFrames = 126;                                                 // as the HL2's packets
std::atomic<bool> gNoThreads{false}, gLateStart{false};
std::atomic<bool> gHoldNext{false}, gHeld{false}, gLetGo{false};
std::atomic<int> gInside{0}, gCalls{0};
std::atomic<double> gLast{0};
std::mutex gIdsMtx;
std::set<pthread_t> gIds;
thread_local bool tHoldLock = false;

// Stays until gLetGo.
void hold() {
    gHeld = true;
    while (!gLetGo) usleep(200);
}
}  // namespace

// Lets a case make a thread fail to start, or start late.
extern "C" int pthread_create(pthread_t *t, const pthread_attr_t *attr, void *(*fn)(void *), void *arg) {
    static auto real = reinterpret_cast<decltype(&pthread_create)>(dlsym(RTLD_NEXT, "pthread_create"));
    if (gNoThreads) return EAGAIN;
    if (!gLateStart) return real(t, attr, fn, arg);
    struct Start { void *(*fn)(void *); void *arg; };
    return real(t, attr, [](void *p) -> void * {
        const Start s = *static_cast<Start *>(p);
        delete static_cast<Start *>(p);
        usleep(200000);
        return s.fn(s.arg);
    }, new Start{fn, arg});
}

// Lets a case hold a producer right before it gets a critical section of the ring.  A
// std::mutex does not come by here, it is locked inside libc++.
extern "C" int pthread_mutex_lock(pthread_mutex_t *m) {
    static auto real = reinterpret_cast<decltype(&pthread_mutex_lock)>(dlsym(RTLD_NEXT, "pthread_mutex_lock"));
    if (tHoldLock) { tHoldLock = false; hold(); }
    return real(m);
}

// What a ring's thread does with a block.  The first one after gHoldNext is held.
static void consume(int n, const double *buff) {
    ++gInside;
    { std::lock_guard<std::mutex> lk(gIdsMtx); gIds.insert(pthread_self()); }
    if (gHoldNext.exchange(false)) hold();
    for (int i = 0; i < 2 * n; ++i) gLast = buff[i];                         // freed by an early close
    ++gCalls;
    --gInside;
}

namespace lyra::wire {
void sendOutbound(int, double *out) { consume(kFrames, out); }
}

namespace {
void openRing(int id) { create_obbuffs(id, 1, 2048, kFrames); }
void feed(int id, double value = 1.0) {
    double in[2 * kFrames];
    for (double &d : in) d = value;
    OutBound(id, kFrames, in);
}
bool waitCalls(int n) {
    for (int i = 0; i < 5000 && gCalls < n; ++i) usleep(1000);
    return gCalls == n;
}
void waitHeld() { while (!gHeld) usleep(200); }
std::thread letGoLater() { return std::thread([] { usleep(200000); gLetGo = true; }); }

void obSlowSender() {
    openRing(0);
    gHoldNext = true;
    feed(0);
    waitHeld();
    std::thread later = letGoLater();
    destroy_obbuffs(0);
    const bool ended = gLetGo && gInside == 0;
    later.join();
    check(ended, "the close returns after the slow sender");
    usleep(100000);                                                          // a late thread shows itself
}
// The mixer goes on while the stream closes.
void obProducerInside() {
    openRing(0);
    std::thread producer([] { tHoldLock = true; feed(0); });
    waitHeld();
    std::thread later = letGoLater();
    destroy_obbuffs(0);
    const bool left = gLetGo;
    check(left, "the close returns after the producer left the ring");
    later.join();
    producer.join();
    feed(0);
    check(true, "a producer with no ring does nothing");
}
void obLateStart() {
    gLateStart = true;
    openRing(0);
    gLateStart = false;
    const auto t = Clock::now();
    destroy_obbuffs(0);
    check(msSince(t) >= 150, "the close waits for a thread that starts late");
    usleep(300000);
}
void obNoThread() {
    gNoThreads = true;
    openRing(0);
    gNoThreads = false;
    const auto t = Clock::now();
    destroy_obbuffs(0);
    destroy_obbuffs(0);
    check(msSince(t) < 300, "a ring whose thread never started closes at once");
}
void obReopen() {
    for (int i = 0; i < 3; ++i) {
        openRing(0);
        gCalls = 0;
        for (int k = 0; k < 10; ++k) feed(0, i + 1.0);
        check(waitCalls(10) && gLast == i + 1.0, "all blocks go through a ring opened again");
        destroy_obbuffs(0);
    }
}
// A stuck sender must not hang the closer, nor lose the memory it still uses, nor touch
// the next ring.
void obStuck() {
    openRing(0);
    gHoldNext = true;
    feed(0);
    waitHeld();
    const auto t = Clock::now();
    destroy_obbuffs(0);
    const int ms = msSince(t);
    check(ms >= 400 && ms < 1500 && gInside == 1, "the close gives up on a stuck sender in time");
    { std::lock_guard<std::mutex> lk(gIdsMtx); gIds.clear(); }
    openRing(0);
    for (int k = 0; k < 5; ++k) feed(0, 2.0);
    check(waitCalls(5), "a new ring works beside the stuck one");
    gLetGo = true;                                                           // the old thread reads its buffer
    check(waitCalls(6) && gLast == 1.0, "the old thread still had its own block");
    usleep(50000);
    for (int k = 0; k < 5; ++k) { feed(0, 2.0); usleep(2000); }
    check(waitCalls(11), "the new ring lost no block");
    std::size_t threads;
    { std::lock_guard<std::mutex> lk(gIdsMtx); threads = gIds.size(); }
    check(threads == 1, "the old thread took none of them");
    destroy_obbuffs(0);
}
void obRounds() {
    std::atomic<bool> stop{false};
    std::thread producer([&stop] { while (!stop) { feed(0); feed(1); usleep(100); } });
    for (int i = 0; i < 60; ++i) {
        openRing(0);
        openRing(1);
        usleep(i % 4 * 500);
        destroy_obbuffs(0);
        destroy_obbuffs(1);
    }
    stop = true;
    producer.join();
    check(true, "60 quick rounds with a busy producer neither hang nor crash");
}

void outTx(int, int n, double *buff) { consume(n, buff); }
void openMixer() {
    int rates[1] = {48000};
    create_aamix(0, 0, kBlock, kBlock, 1, 0, 1, 1.0, 4096, rates, 48000, outTx, 0.0, 0.01, 0.0, 0.01);
}
void feedMic() {
    double mic[2 * kBlock] = {};
    Inbound(kTxStream, kBlock, mic);
}
void cmSlowBlock() {
    openMixer();
    openRadio(outTx);
    gHoldNext = true;
    feedMic();
    waitHeld();
    std::atomic<bool> lockKept{false};
    std::thread later([&lockKept] {
        usleep(200000);
        lockKept = pcm->update[kTxStream].initialized;                       // xcmaster() is inside it
        gLetGo = true;
    });
    destroy_cmaster();
    const bool ended = gLetGo && gInside == 0;
    later.join();
    check(ended, "the quit waits for the transmit block");
    check(lockKept, "the lock around the block is deleted after it");
    destroy_xmtr();
    usleep(100000);
}
void cmNoThread() {
    openMixer();
    gNoThreads = true;
    openRadio(outTx);
    gNoThreads = false;
    const auto t = Clock::now();
    destroy_cmaster();
    check(msSince(t) < 500, "pumps whose threads never started close at once");
    destroy_xmtr();
}
void cmRounds() {
    openMixer();
    for (int i = 0; i < 40; ++i) {
        openRadio(outTx);
        gCalls = 0;
        for (int k = i % 4; k > 0; --k) feedMic();
        if (i % 2 && !waitCalls(i % 4)) check(false, "every block goes through");
        destroy_cmaster();
        destroy_xmtr();
    }
    check(true, "40 quick rounds, idle or just fed, neither hang nor crash");
}

constexpr Case kCases[] = {
    {"ob-slow-sender", obSlowSender}, {"ob-producer-inside", obProducerInside},
    {"ob-late-start", obLateStart},   {"ob-no-thread", obNoThread},
    {"ob-reopen", obReopen},          {"ob-stuck", obStuck},
    {"ob-rounds", obRounds},          {"cm-slow-block", cmSlowBlock},
    {"cm-no-thread", cmNoThread},     {"cm-rounds", cmRounds},
};
}  // namespace

int main(int argc, char **argv) { return runCases(argc, argv, kCases); }
