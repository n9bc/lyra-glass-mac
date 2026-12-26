// The priority macOS gives the calling thread, for the two probes here.
#pragma once

#include <algorithm>
#include <cstdio>

#include <mach/mach_error.h>
#include <mach/mach_init.h>
#include <mach/thread_act.h>
#include <mach/thread_info.h>
#include <pthread.h>

struct PriorityRange {
    int count = 0, curMin = 0, curMax = 0, baseMin = 0, baseMax = 0;
    int failures = 0;
    kern_return_t error = KERN_SUCCESS;

    void read() {                                     // from the measured thread itself
        thread_extended_info_data_t info{};
        mach_msg_type_number_t size = THREAD_EXTENDED_INFO_COUNT;
        const kern_return_t result = thread_info(pthread_mach_thread_np(pthread_self()),
            THREAD_EXTENDED_INFO, reinterpret_cast<thread_info_t>(&info), &size);
        if (result != KERN_SUCCESS) { ++failures; error = result; return; }
        curMin  = count ? std::min(curMin, int(info.pth_curpri)) : info.pth_curpri;
        curMax  = count ? std::max(curMax, int(info.pth_curpri)) : info.pth_curpri;
        baseMin = count ? std::min(baseMin, int(info.pth_priority)) : info.pth_priority;
        baseMax = count ? std::max(baseMax, int(info.pth_priority)) : info.pth_priority;
        ++count;
    }
    void print(const char *when) const {
        if (count)
            std::printf("    priority %s: pth_curpri %d to %d, pth_priority %d to %d (%d reads)\n",
                        when, curMin, curMax, baseMin, baseMax, count);
        if (failures)
            std::printf("    priority %s: thread_info FAILED %d times: %d (%s)\n",
                        when, failures, error, mach_error_string(error));
    }
};
