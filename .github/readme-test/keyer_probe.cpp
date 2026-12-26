// The real CW keyer, driven as cw_keyer_timing does, with its thread's priority at each
// key edge.  It measures and never fails: always exits 0.  No radio.

#include "thread_priority_now.h"
#include "tx/CwKeyer.h"
#include "tx/CwMorse.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>

#include <sys/resource.h>

using Clock = std::chrono::steady_clock;
using Ms = std::chrono::duration<double, std::milli>;

static void measure(const std::string &text, int wpm) {
    std::vector<double> want;                         // up and down edges, from the first
    double at = 0;
    bool down = false;
    for (const auto &e : lyra::tx::cwTextToElements(text, wpm)) {
        if (e.key != down) want.push_back(at);
        down = e.key;
        at += e.durationUs / 1000.0;
    }
    want.push_back(at);                               // the last mark's end

    std::vector<Clock::time_point> got;               // the keyer's thread writes these two
    got.reserve(want.size() + 8);
    PriorityRange priority;
    {
        bool was = false;
        lyra::tx::CwKeyer keyer([&](bool key) {
            const auto now = Clock::now();            // first, so the rest can't make it late
            if (key != was) { got.push_back(now); priority.read(); }
            was = key;
            return true;
        }, [](bool) { return true; });
        keyer.send(text, wpm);
        const auto from = Clock::now();
        while (!keyer.busy() && Clock::now() - from < std::chrono::seconds(2))
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        while (keyer.busy() && Clock::now() - from < std::chrono::seconds(30))
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
    }                                                 // its thread has ended
    std::printf("keyer, %d wpm: %d edges, want %d\n", wpm, int(got.size()), int(want.size()));
    priority.print("at the edges");
    if (got.size() != want.size() || got.size() < 2) {
        std::printf("    NO TIMING: the edges don't match\n");
        return;
    }
    std::vector<double> off, size;                    // signed, and as the test counts it
    for (size_t i = 1; i < want.size(); ++i) {
        off.push_back(Ms(got[i] - got[0]).count() - want[i]);
        size.push_back(std::abs(off.back()));
    }
    std::sort(size.begin(), size.end());
    const auto [least, most] = std::minmax_element(off.begin(), off.end());
    std::printf("    off by %.3f ms (median), %.3f (nine of ten), %.3f (the worst); signed %+.3f to %+.3f\n",
                size[size.size() / 2], size[size.size() * 9 / 10], size.back(), *least, *most);
}

int main() {
    setpriority(PRIO_DARWIN_PROCESS, 0, 0);           // as in the test
    measure("PARIS", 20);
    measure("PARIS PARIS PARIS PARIS", 60);
    return 0;
}
