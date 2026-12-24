// Unit test for recorder/BandHistory: the last three minutes of RX1 IQ, kept
// exactly and read back while they are still being written.  Also built with
// ThreadSanitizer (band_history_tsan).
//   ctest --test-dir build -R '^band_history'

#include "recorder/BandHistory.h"

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <thread>
#include <vector>

using namespace lyra::recorder;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #c); ++failures; } } while (0)

// The radio's samples are 24-bit integers over 2^23; frame k has its own pair.
static int32_t wantI(uint64_t k) { return int32_t((k * 7919u) & 0xFFFFFF) - 0x800000; }
static int32_t wantQ(uint64_t k) { return int32_t((k * 104729u + 12345u) & 0xFFFFFF) - 0x800000; }

static void feedFrames(BandHistory &h, uint64_t from, uint64_t n, const BandMark &m, int chunk = 63) {
    std::vector<double> b(size_t(2 * chunk));
    for (uint64_t k = from; k < from + n;) {
        const int c = int(std::min<uint64_t>(uint64_t(chunk), from + n - k));
        for (int i = 0; i < c; ++i) {
            b[size_t(2 * i)]     = wantI(k + uint64_t(i)) / 8388608.0;
            b[size_t(2 * i + 1)] = wantQ(k + uint64_t(i)) / 8388608.0;
        }
        h.feed(c, b.data(), m);
        k += uint64_t(c);
    }
}

static bool blockIs(const double *v, uint64_t firstFrame) {
    for (uint64_t i = 0; i < uint64_t(BandRing::kFrames); ++i)
        if (v[2 * i] * 8388608.0 != wantI(firstFrame + i) ||
            v[2 * i + 1] * 8388608.0 != wantQ(firstFrame + i)) return false;
    return true;
}

int main() {
    constexpr uint64_t F = BandRing::kFrames;
    std::vector<double> v(size_t(2 * F));
    BandMark m;

    {   // Nothing is kept until it is started.
        BandHistory h;
        feedFrames(h, 0, 5000, {});
        CHECK(!h.ring());
    }
    {   // Every 24-bit value comes back exactly, the two extremes included.
        BandHistory h;
        h.start(1024, 4, 1);
        const std::vector<double> ends = {-1.0, 8388607.0 / 8388608.0, 0.0, -1.0 / 8388608.0};
        h.feed(2, ends.data(), {14100000, 14074000, 1, 1000});
        feedFrames(h, 2, F - 2, {14100000, 14074000, 1, 1001});
        const auto r = h.ring();
        CHECK(r && r->head() == 1);
        CHECK(r->read(0, v.data(), &m));
        CHECK(v[0] == ends[0] && v[1] == ends[1] && v[2] == ends[2] && v[3] == ends[3]);
        CHECK(v[4] * 8388608.0 == wantI(2) && v[2 * F - 1] * 8388608.0 == wantQ(F - 1));
        CHECK(m.centerHz == 14100000 && m.dialHz == 14074000 && m.mode == 1 && m.utcMs == 1000);
        CHECK(!r->read(1, v.data(), &m));       // not written yet
    }
    {   // Reach, and the wrap: 4 s kept, 1 s spare, one block a second.
        BandHistory h;
        h.start(1024, 4, 1);
        const auto r = h.ring();
        CHECK(r->oldest() == 0);
        feedFrames(h, 0, 3 * F, {});
        CHECK(r->head() == 3 && r->oldest() == 0);
        feedFrames(h, 3 * F, 20 * F, {});
        CHECK(r->head() == 23 && r->oldest() == 19);
        for (uint64_t b = r->oldest(); b < r->head(); ++b)
            CHECK(r->read(b, v.data(), &m) && blockIs(v.data(), b * F));
        CHECK(r->read(18, v.data(), &m));       // the spare second
        CHECK(!r->read(17, v.data(), &m));      // overwritten
    }
    {   // The centre, dial and mode are the ones each block began with.
        BandHistory h;
        h.start(1024, 10, 1);
        feedFrames(h, 0, 2 * F, {7030000, 7031000, 3, 50});
        feedFrames(h, 2 * F, 2 * F, {14100000, 14200000, 1, 90});
        const auto r = h.ring();
        CHECK(r->read(1, v.data(), &m) && m.centerHz == 7030000 && m.mode == 3);
        CHECK(r->read(2, v.data(), &m) && m.centerHz == 14100000 && m.dialHz == 14200000 && m.mode == 1);
        CHECK(r->mark(2).utcMs == 90 && r->mark(0).utcMs == 50);
    }
    {   // Left out while transmitting: the frames join up, the clock shows the gap.
        BandHistory h;
        h.start(1024, 10, 1);
        feedFrames(h, 0, F, {7030000, 7030000, 0, 1000});
        feedFrames(h, F, F, {7030000, 7030000, 0, 61000});
        const auto r = h.ring();
        CHECK(r->head() == 2);
        CHECK(r->read(1, v.data(), &m) && blockIs(v.data(), F) && m.utcMs == 61000);
    }
    {   // Nor is a part block when no IQ came in between, even if the new ring
        // is where the old one was in memory (a reconnect while stopped).
        BandHistory h;
        int same = 0;
        for (int go = 0; go < 50; ++go) {
            h.start(1024, 4, 1);
            const void *was = h.ring().get();
            feedFrames(h, 7 * F, 500, {7030000, 7030000, 3, 1});
            h.stop();
            h.start(1024, 4, 1);
            same += h.ring().get() == was;
            feedFrames(h, 0, F, {14100000, 14100000, 1, 2});
            const auto r = h.ring();
            CHECK(r->head() == 1 && r->read(0, v.data(), &m) && blockIs(v.data(), 0) && m.centerHz == 14100000);
            h.stop();
        }
        std::printf("a new ring where the old one was: %d of 50\n", same);
    }
    {   // A new rate starts afresh; whoever holds the old ring can still read it.
        BandHistory h;
        h.start(96000);
        feedFrames(h, 0, 5 * F, {});
        const auto old = h.ring();
        feedFrames(h, 5 * F, 10, {});           // a part block is not carried over
        h.start(192000);
        const auto r = h.ring();
        CHECK(r != old && r->rate() == 192000 && r->head() == 0);
        CHECK(old->read(4, v.data(), &m) && blockIs(v.data(), 4 * F));
        feedFrames(h, 0, F, {});
        CHECK(r->head() == 1 && r->read(0, v.data(), &m) && blockIs(v.data(), 0));
        // Three minutes at each rate the radio has, and what it takes.
        for (int rate : {96000, 192000, 384000}) {
            h.start(rate);
            CHECK(h.ring()->reachBlocks() * F >= uint64_t(rate) * 180);
            CHECK(h.ring()->reachBlocks() * F < uint64_t(rate) * 180 + F);
            std::printf("memory at %d kHz: %.0f MB\n", rate / 1000, double(h.ring()->bytes()) / 1e6);
        }
        h.stop();
        CHECK(!h.ring());
        feedFrames(h, 0, F, {});                // no crash
    }
    {   // Two readers at full reach while the band is written far faster than
        // real time, and the history is restarted under the writer.  A block
        // is either exact or refused, never a mix.
        BandHistory h;
        h.start(1024, 24, 8);
        auto r = h.ring();
        std::atomic<bool> stop{false};
        std::atomic<uint64_t> good{0}, refused{0}, bad{0};
        std::thread writer([&] { uint64_t k = 0; while (!stop) { feedFrames(h, k, F, {}, 126); k += F; } });
        auto reader = [&] {
            std::vector<double> b(size_t(2 * F));
            BandMark mk;
            while (!stop) {
                if (r->head() == 0) continue;
                const uint64_t at = r->oldest();
                if (!r->read(at, b.data(), &mk)) { ++refused; continue; }
                if (blockIs(b.data(), at * F)) ++good; else ++bad;
            }
        };
        std::thread a(reader), b(reader);
        std::this_thread::sleep_for(std::chrono::milliseconds(700));
        for (int i = 0; i < 20; ++i) h.start(1024, 24, 8);   // swaps under the writer
        stop = true;
        writer.join(); a.join(); b.join();
        CHECK(good > 100);
        CHECK(bad == 0);
        std::printf("race: %llu exact, %llu refused\n", (unsigned long long)good.load(), (unsigned long long)refused.load());
    }
    {   // Mode names go to numbers and back.
        for (const char *n : {"LSB", "USB", "CWU", "CWL", "DIGU", "DIGL", "AM", "SAM", "FM", "DSB"})
            CHECK(bandModeName(bandModeIndex(n)) == n);
        CHECK(bandModeIndex("nonsense") == -1 && bandModeName(-1).empty() && bandModeName(99).empty());
    }
    std::printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    return failures ? 1 : 0;
}
