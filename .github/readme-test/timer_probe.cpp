// How late does this machine wake a thread?  A control for cw_keyer_timing: the same
// kind of waits, without the keyer.  It measures and never fails: always exits 0.
//   clang++ -std=c++20 -O2 -Isrc .github/readme-test/timer_probe.cpp src/platform/thread_priority.cpp

#include "platform/thread_priority.h"
#include "thread_priority_now.h"

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

#include <mach/mach_error.h>
#include <mach/mach_init.h>
#include <mach/mach_time.h>
#include <mach/thread_act.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <sys/resource.h>
#include <sys/sysctl.h>

using Ns = std::int64_t;
static constexpr Ns kMs = 1'000'000;
static constexpr Ns kPeriod = 5 * kMs;                // what CwKeyer asks for

static mach_timebase_info_data_t timebase{};
static std::uint64_t toTicks(Ns ns) { return std::uint64_t(ns) * timebase.denom / timebase.numer; }

static Ns steadyNow() {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}
static Ns machNow() { return Ns(mach_absolute_time() * timebase.numer / timebase.denom); }

// The values that thread_priority.cpp works out for the same period.
static void realTime() {
    thread_time_constraint_policy_data_t policy{};
    policy.period      = std::uint32_t(toTicks(kPeriod));
    policy.computation = std::uint32_t(toTicks(kPeriod / 8));
    policy.constraint  = std::uint32_t(toTicks(kPeriod / 2));
    policy.preemptible = 0;
    const kern_return_t result = thread_policy_set(
        pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
        reinterpret_cast<thread_policy_t>(&policy), THREAD_TIME_CONSTRAINT_POLICY_COUNT);
    if (result != KERN_SUCCESS)
        std::printf("thread_policy_set FAILED: %d (%s); the next case is an ordinary thread\n",
                    result, mach_error_string(result));
}

static void projectRealTime() {
    const bool ok = lyra::platform::promoteCurrentThreadToRealTime(kPeriod);
    std::printf("promoteCurrentThreadToRealTime returned %s: %s\n", ok ? "true" : "false",
                lyra::platform::realTimeSchedulingStatus());
}

static void conditionWait(Ns deadline) {
    std::mutex m;
    std::condition_variable cv;
    std::unique_lock<std::mutex> lk(m);
    cv.wait_until(lk, std::chrono::steady_clock::time_point(std::chrono::nanoseconds(deadline)),
                  [] { return false; });
}

static void machWait(Ns deadline) {
    const kern_return_t result = mach_wait_until(toTicks(deadline));
    if (result != KERN_SUCCESS)
        std::printf("mach_wait_until FAILED: %d (%s)\n", result, mach_error_string(result));
}

// The longest time between two looks at the clock: how long this thread lost the CPU.
static Ns longestPause = 0;
static void busyWait(Ns deadline) {
    for (Ns last = steadyNow(); last < deadline;) {
        const Ns now = steadyNow();
        longestPause = std::max(longestPause, now - last);
        last = now;
    }
}

static void measure(const char *name, const std::function<void()> &prepare, Ns (*now)(),
                    void (*waitUntil)(Ns)) {
    std::vector<double> late;
    late.reserve(130);
    PriorityRange before, awake;
    std::thread([&] {
        prepare();
        before.read();
        Ns deadline = now();
        for (int i = 0; i < 130; ++i) {
            deadline += (i < 100 ? 20 : 60) * kMs;    // deadlines are absolute, like the keyer's
            waitUntil(deadline);
            late.push_back(double(now() - deadline) / kMs);
            awake.read();                             // after the clock, so it adds nothing
        }
    }).join();
    std::sort(late.begin(), late.end());
    std::printf("%-42s %d waits late by %.3f ms (median), %.3f (nine of ten), %.3f (the worst)\n",
                name, int(late.size()), late[late.size() / 2], late[late.size() * 9 / 10], late.back());
    before.print("at the start");
    awake.print("after the waits");
}

static void printSysctl(const char *name) {
    int value = 0;
    size_t size = sizeof value;
    if (sysctlbyname(name, &value, &size, nullptr, 0) == 0) std::printf("%s %d, ", name, value);
    else std::printf("%s unknown, ", name);
}

int main() {
    setpriority(PRIO_DARWIN_PROCESS, 0, 0);           // as in the test
    mach_timebase_info(&timebase);
    double load = -1;
    getloadavg(&load, 1);
    printSysctl("hw.ncpu");
    printSysctl("kern.hv_vmm_present");
    std::printf("1 minute load %.2f\n", load);

    const auto ordinary = [] {};
    measure("ordinary, condition_variable", ordinary, steadyNow, conditionWait);
    measure("real-time, condition_variable", realTime, steadyNow, conditionWait);
    measure("real-time, mach_wait_until", realTime, machNow, machWait);
    measure("ordinary, never sleeps", ordinary, steadyNow, busyWait);
    std::printf("    its longest pause: %.3f ms\n", double(longestPause) / kMs);
    measure("project's real-time, condition_variable", projectRealTime, steadyNow, conditionWait);
    return 0;
}
