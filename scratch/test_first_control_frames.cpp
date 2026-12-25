// The first C&C frames of a session, from the real FrameComposer: wherever the
// round robin stopped last time, the PA frame (0x09) goes out before the two that
// set up and arm the radio's CW keyer (0x0b, 0x0f), and it carries the hold.
// And send_pa_frame_next(), for a hold that can't wait for its turn.
// And the key of software CW, which every datagram has room for: the TX frequency
// and the drive (0x01, 0x09) it belongs to go ahead of it.
// Stub wire layer, no radio.
//   ctest --test-dir build -R '^first_control_frames$'

#include "wire/FrameComposer.h"
#include "wire/Hl2IoBoard.h"
#include "wire/RadioNet.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdio>
#include <utility>
#include <vector>

// hl2_ioboard_test_stubs.cpp
extern std::uint8_t g_hl2iob_test_dg[1024];
void hl2iob_test_wire_setup();

namespace {

// What the radio knows, and does with a key: each USB frame is a command, then 63 samples.
struct Radio {
    int hz = 0, drive = 0;
    bool pa = false, key = false;
    int keyHz = 0, keyDrive = 0;              // as the key last closed
    bool keyPa = false;
    int wrongHz = 0, wrongDrive = 0;          // samples keyed on another than the last one set
    std::vector<std::array<int, 2>> sent;     // the addresses of each datagram

    // One datagram, with the key down in the samples from..to.
    void datagram(int from = 0, int to = 0, bool lost = false) {
        using namespace lyra::wire;
        char samples[1008] = {};
        for (int i = from; i < to; ++i) samples[8 * i + 5] = samples[8 * i + 7] = 0x09;
        write_main_loop_hl2(samples);
        const std::uint8_t *d = g_hl2iob_test_dg;
        sent.push_back({(d[3] >> 1) & 0x3f, (d[515] >> 1) & 0x3f});
        if (lost) return;
        for (int half = 0; half < 2; ++half, d += 512) {
            if (sent.back()[half] == 0x01) hz = d[4] << 24 | d[5] << 16 | d[6] << 8 | d[7];
            if (sent.back()[half] == 0x09) { drive = d[4]; pa = (d[5] & 0x08) != 0; }
            for (int i = 0; i < 63; ++i) {
                const bool down = d[8 + 8 * i + 5] & 1;
                if (down && !key) { keyHz = hz; keyDrive = drive; keyPa = pa; }
                key = down;
                wrongHz += down && hz != prn->tx[0].frequency;
                wrongDrive += down && drive != prn->tx[0].drive_level;
            }
        }
    }
    void run(int datagrams, bool down = false) { while (datagrams--) datagram(0, down ? 126 : 0); }
};

int failures = 0;
#define CHECK(c, ...) do { if (!(c)) { std::printf("FAIL line %d  %s: ", __LINE__, #c); \
    std::printf(__VA_ARGS__); std::printf("\n"); ++failures; } } while (0)

// The order of the round robin, without IO-board frames and without what jumped the queue.
std::vector<int> turns(const Radio &r, size_t from)
{
    std::vector<int> all;
    for (size_t i = from; i < r.sent.size(); ++i)
        for (int a : r.sent[i]) if (a != lyra::wire::hl2iob::kBus2CmdAddr) all.push_back(a);
    return all;
}

// The slip rule of Hl2IoBoard.h: no IO-board frame beside a 0x00 or 0x09 frame, or right after one.
int ioFramesOf(const Radio &r)
{
    int frames = 0;
    const auto own = [](int a) { return a == 0x00 || a == 0x09; };
    for (size_t i = 0; i < r.sent.size(); ++i) {
        CHECK(r.sent[i][0] != lyra::wire::hl2iob::kBus2CmdAddr, "datagram %d", int(i));
        if (r.sent[i][1] != lyra::wire::hl2iob::kBus2CmdAddr) continue;
        ++frames;
        CHECK(!own(r.sent[i][0]), "datagram %d", int(i));
        if (i) CHECK(!own(r.sent[i - 1][1]), "datagram %d", int(i));
    }
    return frames;
}

void tuneThenKey()
{
    using namespace lyra::wire;
    constexpr int kA = 14030000, kB = 14052000;
    int io = 0, late = 0;
    prn->cw.cw_enable = 1;
    for (const bool iob : {false, true}) for (int step = 0; step < 38; ++step) {
        // Settled on one frequency, and `step` datagrams further: both frames of a datagram
        // at every place of the round robin, and the IO board at every one of its own.
        const auto settled = [&](bool pa = true) {
            if (iob) hl2iob::init_for_open(true); else hl2iob::stop();
            restart_control_frames();
            set_pa_on(true, !pa);
            set_tx_freq(kA);
            set_drive_level(100);
            Radio r;
            r.run(40 + step);
            CHECK(r.hz == kA && r.drive == 100 && r.pa == pa, "step %d", step);
            return r;
        };
        for (const int at : {0, 40, 63, 100}) {       // the first sample with the key
            Radio r = settled();
            set_tx_freq(kB);
            r.datagram(at, 126);
            r.run(12, true);
            CHECK(r.keyHz == kB, "IO board %d, step %d, sample %d: %d Hz, %d samples", iob, step, at, r.keyHz, r.wrongHz);
            late = std::max(late, r.wrongHz);
            io += ioFramesOf(r);

            r = settled();
            set_drive_level(20);
            r.datagram(at, 126);
            r.run(12, true);
            CHECK(r.keyDrive == 20, "IO board %d, step %d, sample %d: drive %d", iob, step, at, r.keyDrive);
            io += ioFramesOf(r);

            // Both: the frequency is the first, and the drive comes in the same datagram.
            r = settled();
            set_tx_freq(kB);
            set_drive_level(20);
            r.datagram(at, 126);
            r.run(12, true);
            CHECK(r.keyHz == kB && r.wrongDrive <= 63, "IO board %d, step %d, sample %d: %d Hz, drive late %d",
                  iob, step, at, r.keyHz, r.wrongDrive);
            io += ioFramesOf(r);
        }
        // The first datagram with the key is lost.
        Radio r = settled();
        set_tx_freq(kB);
        r.datagram(0, 126, true);
        r.run(12, true);
        CHECK(r.keyHz == kB, "IO board %d, step %d: %d Hz", iob, step, r.keyHz);
        // Or the one that had the new frequency in its turn, before the key.
        r = settled();
        set_tx_freq(kB);
        while (r.sent.back()[0] != 0x01 && r.sent.back()[1] != 0x01) r.datagram(0, 0, true);
        r.run(12, true);
        CHECK(r.keyHz == kB, "IO board %d, step %d: %d Hz", iob, step, r.keyHz);

        // The PA goes off: that comes first, as ever.
        r = settled();
        set_tx_freq(kB);
        set_pa_on(true, true);
        send_pa_frame_next();
        r.datagram(0, 126);
        CHECK(r.sent.back()[0] == 0x09 && !r.pa && !r.keyPa, "IO board %d, step %d", iob, step);
        r.run(1, true);
        CHECK(r.sent.back()[0] == 0x09 && r.hz == kB, "IO board %d, step %d", iob, step);
        io += ioFramesOf(r);
        // Also where nothing asked for that: the PA switch.  Off for good, the frequency is first.
        r = settled();
        set_tx_freq(kB);
        set_pa_on(false, false);
        r.datagram(0, 126);
        CHECK(r.sent.back()[0] == 0x09 && !r.pa && !r.keyPa && r.hz == kB, "IO board %d, step %d", iob, step);
        r = settled(false);
        set_tx_freq(kB);
        set_drive_level(20);
        r.datagram(0, 126);
        CHECK(r.keyHz == kB && r.drive == 20, "IO board %d, step %d: %d Hz", iob, step, r.keyHz);
        // It comes back on: the frequency is there before it.
        r = settled(false);
        set_tx_freq(kB);
        set_pa_on(true, false);
        send_pa_frame_next();
        r.datagram(0, 126);
        CHECK(r.keyHz == kB && r.pa, "IO board %d, step %d: %d Hz", iob, step, r.keyHz);
        r.run(1, true);
        io += ioFramesOf(r);

        // Without a key, tuning changes nothing on the wire but the frequency, and with
        // the key down already it waits for its turn as well.
        Radio plain = settled();
        plain.run(60);
        for (const bool down : {false, true}) {
            r = settled();
            if (down) r.run(6, true); else r.run(6);
            for (int i = 0; i < 54; ++i) { set_tx_freq(kB + i); r.run(1, down); }
            CHECK(r.sent == plain.sent, "IO board %d, step %d, key %d", iob, step, down);
        }
        set_tx_freq(kA);
        // CW with nothing tuned before it: not a frame out of turn.
        r = settled();
        for (int i = 0; i < 60; ++i) r.run(1, i % 16 < 8);
        CHECK(r.sent == plain.sent, "IO board %d, step %d", iob, step);
        // Tuning all the time under fast dits, and the drive with it: everything else
        // still has its turn.
        r = settled();
        const size_t from = r.sent.size();
        for (int i = 0; i < 160; ++i) {
            set_tx_freq(kB + i);
            set_drive_level(20 + i);
            r.run(1, i % 16 < 8);
        }
        std::array<int, 64> last;
        last.fill(int(from) - 1);
        int longest = 0;
        for (size_t i = from; i < r.sent.size(); ++i)
            for (int a : r.sent[i]) if (a != hl2iob::kBus2CmdAddr) {
                longest = std::max(longest, int(i) - last[a]);
                last[a] = int(i);
            }
        for (int a : turns(plain, 0)) longest = std::max(longest, int(r.sent.size()) - last[a]);
        CHECK(longest <= 14, "IO board %d, step %d: %d datagrams", iob, step, longest);
        io += ioFramesOf(r);
    }
    CHECK(io > 0, "no IO-board frame in all of it");
    if (late) std::printf("the key was ahead of its frequency by up to %d samples, %.1f ms\n", late, late / 48.0);
    hl2iob::stop();
    prn->cw.cw_enable = 0;
}

}  // namespace

int main()
{
    using namespace lyra::wire;
    hl2iob_test_wire_setup();
    static const char samples[1008] = {};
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
    tuneThenKey();
    std::printf("first_control_frames: %d failed\n", failures);
    return failures ? 1 : 0;
}
