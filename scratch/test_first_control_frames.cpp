// The first C&C frames of a session, from the real FrameComposer: wherever the
// round robin stopped last time, the PA frame (0x09) goes out before the two that
// set up and arm the radio's CW keyer (0x0b, 0x0f), and it carries the hold.
// And send_pa_frame_next(), for a hold that can't wait for its turn.
// Stub wire layer, no radio.
//   ctest --test-dir build -R '^first_control_frames$'

#include "wire/FrameComposer.h"
#include "wire/Hl2IoBoard.h"
#include "wire/RadioNet.h"

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <utility>
#include <vector>

// hl2_ioboard_test_stubs.cpp
extern std::uint8_t g_hl2iob_test_dg[1024];
void hl2iob_test_wire_setup();

int main()
{
    using namespace lyra::wire;
    hl2iob_test_wire_setup();
    static const char samples[1008] = {};
    int failures = 0;
    for (int stoppedAt = 0; stoppedAt < 19; ++stoppedAt) {
        for (const bool held : {false, true}) {
            restart_control_frames();
            for (int i = 0; i < stoppedAt; ++i) write_main_loop_hl2(samples);   // a session

            restart_control_frames();
            set_pa_on(true, held);
            prn->cw.cw_enable = 1;
            int paAt = -1, keyerAt = -1, frame = 0;
            bool on = false;
            for (int datagram = 0; datagram < 20; ++datagram) {
                write_main_loop_hl2(samples);
                for (int half = 0; half < 2; ++half, ++frame) {
                    const std::uint8_t *cc = g_hl2iob_test_dg + 512 * half + 3;
                    const int address = (cc[0] >> 1) & 0x3f;
                    if (address == 0x09 && paAt < 0) { paAt = frame; on = (cc[2] & 0x08) != 0; }
                    if ((address == 0x0b || address == 0x0f) && keyerAt < 0) keyerAt = frame;
                }
            }
            if (paAt < 0 || keyerAt < 0 || paAt > keyerAt || on == held) {
                std::printf("FAIL stopped at %d, held %d: PA frame %d (on %d), keyer frame %d\n",
                            stoppedAt, held, paAt, on, keyerAt);
                ++failures;
            }
        }
    }

    // send_pa_frame_next(): the PA frame opens the next two datagrams, wherever the
    // round robin is and with IO-board frames in between or not, and the round robin
    // goes on without a gap.
    int ioFrames = 0;
    for (const bool iob : {false, true}) {
        hl2iob::publish(hl2iob::pack({true, true, true, false, 1, 2, 14074000}));
        for (int from = 0; from < 40; ++from) {
            const auto fresh = [iob] {
                if (iob) hl2iob::init_for_open(true); else hl2iob::stop();
                restart_control_frames();
            };
            fresh();
            set_pa_on(true, false);
            const auto next = [] {
                write_main_loop_hl2(samples);
                const std::uint8_t *cc = g_hl2iob_test_dg + 3;
                return std::pair{(cc[0] >> 1) & 0x3f, (cc[512] >> 1) & 0x3f};
            };
            std::vector<int> plain, with;             // the round robin, IO board left out
            const auto add = [&ioFrames](std::vector<int> &to, int address) {
                if (address == hl2iob::kBus2CmdAddr) ++ioFrames; else to.push_back(address);
            };
            for (int i = 0; i < from + 30; ++i) { const auto [a, b] = next(); add(plain, a); add(plain, b); }
            fresh();
            for (int i = 0; i < from; ++i) { const auto [a, b] = next(); add(with, a); add(with, b); }
            set_pa_on(true, true);
            send_pa_frame_next();
            for (int i = 0; i < 2; ++i) {
                const auto [a, b] = next();
                if (a != 0x09 || (g_hl2iob_test_dg[5] & 0x08)) {
                    std::printf("FAIL next, from %d, IO board %d: datagram %d begins with 0x%02x\n", from, iob, i, a);
                    ++failures;
                }
                add(with, b);
            }
            for (int i = 0; i < 25; ++i) { const auto [a, b] = next(); add(with, a); add(with, b); }
            const size_t n = std::min(plain.size(), with.size());
            if (n < size_t(2 * from + 30) || !std::equal(with.begin(), with.begin() + n, plain.begin())) {
                std::printf("FAIL next, from %d, IO board %d: the round robin has a gap\n", from, iob);
                ++failures;
            }
        }
    }
    if (!ioFrames) { std::printf("FAIL no IO-board frame in all of it\n"); ++failures; }
    std::printf("first_control_frames: %d failed\n", failures);
    return failures ? 1 : 0;
}
