// Can this machine time CW at all?  The virtual Macs that GitHub provides wake even a
// bare real-time timer some ms late, and now and then much later, so a late key edge
// there says nothing about the keyer.  A test may then be skipped, never passed.
// A skip can also hide an edge that is late by our own fault: run these on a real Mac,
// where they are never skipped.  Long stalls are rare, so a cw_protection_gap_* test that
// is skipped every time needs looking at: its gap may really be wrong.
#pragma once

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>
#ifdef __APPLE__
#include <mach/mach_init.h>
#include <mach/mach_time.h>
#include <mach/thread_act.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <sys/sysctl.h>
#endif

namespace bare_timer {

inline constexpr double kLimitMs = 1.0;               // for nine waits of ten
inline constexpr int kSkipped = 77;                   // the tests' SKIP_RETURN_CODE

inline bool virtualMac() {
#ifdef __APPLE__
    int value = 0;
    size_t size = sizeof value;
    return sysctlbyname("kern.hv_vmm_present", &value, &size, nullptr, 0) == 0 && value == 1;
#else
    return false;
#endif
}

// How late a real-time thread's timed waits end, in ms, sorted.  Empty if macOS refuses
// the policy.  The timer uses none of the project's code.  In test_cw_protection the engine's
// threads are still there, and one that hogs the CPU would delay the timer too.
inline std::vector<double> lateness() {
    std::vector<double> late;
#ifdef __APPLE__
    std::thread([&late] {
        mach_timebase_info_data_t base{};
        if (mach_timebase_info(&base) != KERN_SUCCESS) return;
        const auto ticks = [&base](std::uint64_t ns) { return std::uint32_t(ns * base.denom / base.numer); };
        thread_time_constraint_policy_data_t policy{};
        policy.period      = ticks(5'000'000);        // what CwKeyer asks for
        policy.computation = ticks(625'000);
        policy.constraint  = ticks(2'500'000);
        policy.preemptible = 0;
        if (thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
                              reinterpret_cast<thread_policy_t>(&policy),
                              THREAD_TIME_CONSTRAINT_POLICY_COUNT) != KERN_SUCCESS) return;
        std::mutex m;
        std::condition_variable cv;
        std::unique_lock<std::mutex> lk(m);
        auto deadline = std::chrono::steady_clock::now();
        for (int i = 0; i < 130; ++i) {               // about as many as cw_keyer_timing has edges
            deadline += std::chrono::milliseconds(i < 100 ? 20 : 60);
            cv.wait_until(lk, deadline, [] { return false; });
            late.push_back(std::chrono::duration<double, std::milli>(
                std::chrono::steady_clock::now() - deadline).count());
        }
    }).join();
    std::sort(late.begin(), late.end());
#endif
    return late;
}

// A virtual Mac whose own timers miss the limit; says so.  Takes 4 s there.
inline bool notMeasurable() {
    if (!virtualMac()) return false;
    const std::vector<double> late = lateness();
    if (late.empty() || late[late.size() * 9 / 10] < kLimitMs) return false;
    std::printf("not measurable here: this virtual Mac's own timers are late by %.3f ms (median), "
                "%.3f (nine of ten), %.3f (the worst); the limit is %.3f\n",
                late[late.size() / 2], late[late.size() * 9 / 10], late.back(), kLimitMs);
    return true;
}

}  // namespace bare_timer
