// Instant replay (src/dsp/InstantReplay.h).  Each frame's sample is its own
// number, so what is heard says when it was received.
#include "dsp/InstantReplay.h"
#include "check.h"

#include <cmath>

using lyra::dsp::InstantReplay;

struct Rig {
    static constexpr int kRate = 1000, kBlock = 50;
    InstantReplay replay;
    long now = 0;
    double heard = 0, right = 0;
    Rig() { replay.enable(kRate); }
    // Runs for some seconds; heard is the last frame's sample.
    void run(double sec, bool tx = false) {
        for (int b = 0; b < int(std::lround(sec * kRate / kBlock)); ++b) {
            double in[2 * kBlock];
            for (int f = 0; f < kBlock; ++f, ++now) { in[2 * f] = double(now); in[2 * f + 1] = -double(now); }
            const double *out = replay.process(in, kBlock, tx);
            heard = out[2 * kBlock - 2]; right = out[2 * kBlock - 1];
        }
    }
    double lag() const { return (double(now - 1) - heard) / kRate; }
};

TEST(live_until_pressed) {
    Rig r; r.run(20);
    CHECK(r.lag() == 0);
    CHECK(r.replay.backSec() == 0);
}
TEST(one_press_plays_the_last_15_seconds_and_returns_to_live) {
    Rig r; r.run(30); r.replay.press(); r.run(5);
    CHECK(r.lag() == 15);
    CHECK(r.right == -r.heard);
    CHECK(r.replay.backSec() == 15);
    r.run(9);  CHECK(r.lag() == 15);
    r.run(2);  CHECK(r.lag() == 0);
    CHECK(r.replay.backSec() == 0);
}
TEST(each_press_goes_15_further_back_up_to_a_minute) {
    Rig r; r.run(100);
    const long pressed = r.now;
    for (int want : {15, 30, 45, 60, 60}) {
        r.replay.press(); r.run(1);
        CHECK(r.replay.backSec() == want);
        CHECK(r.heard == double(pressed - want * Rig::kRate + Rig::kRate - 1));
    }
    r.run(60);
    CHECK(r.lag() == 0);
}
TEST(audio_received_during_a_replay_can_be_replayed) {
    Rig r; r.run(30); r.replay.press(); r.run(20);
    r.replay.press(); r.run(1);
    CHECK(r.lag() == 15);
}
TEST(stop_goes_back_to_live) {
    Rig r; r.run(30); r.replay.press(); r.run(2); r.replay.stop(); r.run(1);
    CHECK(r.lag() == 0);
    CHECK(r.replay.backSec() == 0);
}
TEST(transmitting_ends_it_and_is_not_kept) {
    Rig r; r.run(30); r.replay.press(); r.run(2);
    const long keyed = r.now;
    r.run(10, true);
    CHECK(r.replay.backSec() == 0);
    CHECK(r.lag() == 0);
    r.replay.press(); r.run(1, true);           // a press on the air does nothing later either
    r.run(1); CHECK(r.lag() == 0);
    r.replay.press(); r.run(1);                 // 14 s of receiving before the key, 1 s after
    CHECK(r.heard == double(keyed - 14 * Rig::kRate + Rig::kRate - 1));
}
TEST(soon_after_connecting_it_plays_what_there_is) {
    Rig r; r.run(5); r.replay.press(); r.run(1);
    CHECK(r.heard == double(Rig::kRate - 1));
    r.run(5); CHECK(r.lag() == 0);
}
TEST(long_after_connecting_the_oldest_audio_is_still_right) {
    Rig r; r.run(500);
    const long pressed = r.now;
    for (int i = 0; i < 4; ++i) r.replay.press();
    r.run(59);
    CHECK(r.heard == double(pressed - Rig::kRate - 1));
}
TEST(off_unless_enabled) {
    InstantReplay p; double in[4] = {1, 2, 3, 4};
    p.press();
    CHECK(p.process(in, 2, false) == in);
}

int main() { return runAll(); }
