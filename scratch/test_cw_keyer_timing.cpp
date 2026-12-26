// The software CW keyer (src/tx/CwKeyer) makes each key edge on time: the end of an
// element is a timed wait, and macOS lets an ordinary thread oversleep by some ms.
// No radio and no load.
// Skipped on a virtual Mac whose own timers miss the limit (bare_timer.h). A wrong
// number of edges fails there too.
//   ctest --test-dir build -R '^cw_keyer_timing$'

#include "bare_timer.h"
#include "tx/CwKeyer.h"
#include "tx/CwMorse.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>
#ifdef __APPLE__
#include <sys/resource.h>
#endif

using Clock = std::chrono::steady_clock;
using Ms = std::chrono::duration<double, std::milli>;

static int failures = 0;
static bool measurable = true;                        // if not, only the edge count is judged

static void onTime(const std::string &text, int wpm) {
    std::vector<double> want;                         // up and down edges, from the first
    double at = 0;
    bool down = false;
    for (const auto &e : lyra::tx::cwTextToElements(text, wpm)) {
        if (e.key != down) want.push_back(at);
        down = e.key;
        at += e.durationUs / 1000.0;
    }
    want.push_back(at);                               // the last mark's end

    std::vector<Clock::time_point> got;               // the keyer's thread writes
    got.reserve(want.size() + 8);
    {
        bool was = false;
        lyra::tx::CwKeyer keyer([&](bool key) {
            if (key != was) got.push_back(Clock::now());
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
    if (got.size() != want.size()) {
        std::printf("FAIL %d wpm: %d edges, want %d\n", wpm, int(got.size()), int(want.size()));
        ++failures;
        return;
    }
    std::vector<double> off;
    for (size_t i = 1; i < want.size(); ++i)
        off.push_back(std::abs(Ms(got[i] - got[0]).count() - want[i]));
    std::sort(off.begin(), off.end());
    // Nine of ten, so that a rare late one on a busy Mac isn't a failure.
    const double most = off[off.size() * 9 / 10];
    const bool good = most < bare_timer::kLimitMs;
    std::printf("%s %d wpm: %d edges off by %.3f ms (median), %.3f (nine of ten), %.3f (the worst)\n",
                !measurable ? "timing not judged," : good ? "ok  " : "FAIL", wpm, int(got.size()), off[off.size() / 2], most, off.back());
    if (measurable && !good) ++failures;
}

int main() {
#ifdef __APPLE__
    setpriority(PRIO_DARWIN_PROCESS, 0, 0);   // a background job's policy makes timers up to 100 ms late
#endif
    measurable = !bare_timer::notMeasurable();
    onTime("PARIS", 20);
    onTime("PARIS PARIS PARIS PARIS", 60);
    return failures ? 1 : measurable ? 0 : bare_timer::kSkipped;
}
