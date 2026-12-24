// Lyra — BandHistory: the last three minutes of RX1's IQ, in memory, so that
// the whole band can be heard and tuned again (recorder/BandReplay).
//
// The HL2's samples are 24-bit, and are kept exactly.  Each block of 1024
// frames also holds where the radio was: the centre, the dial, the mode and
// the time.  Frames run on without a gap: whatever is not fed (transmitting)
// is left out, and only the times show it.
//
// feed() runs on the IQ thread: no lock, no allocation, no disk.  start() and
// stop() are for the main thread.  Any number of readers, each on its own
// thread, read a ring they hold; a block that was overwritten meanwhile is
// refused, never returned mixed.  Nothing is kept until start().
//
// Qt-free (scratch/test_band_history.cpp).

#pragma once

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace lyra::recorder {

// Where the radio was: mode is a bandModeIndex, or -1 for not known.
struct BandMark {
    int64_t centerHz = 0;
    int64_t dialHz   = 0;
    int     mode     = -1;
    int64_t utcMs    = 0;
};

int         bandModeIndex(std::string_view name);   // -1 for a mode Lyra doesn't have
std::string bandModeName(int index);                // "" for -1

class BandRing {
public:
    static constexpr int kFrames = 1024;            // in a block

    BandRing(int rate, int reachSec, int spareSec);

    int         rate()        const { return rate_; }
    uint64_t    id()          const { return id_; }        // never 0, never used again
    uint64_t    reachBlocks() const { return reach_; }
    std::size_t bytes()       const { return blocks_.size() * sizeof(Block); }

    // Blocks written so far; the newest is head() - 1.
    uint64_t head()   const { return head_.load(std::memory_order_acquire); }
    // The oldest block on offer.  The spare behind it is there so that a
    // reader starting from it is never overtaken.
    uint64_t oldest() const { const uint64_t h = head(); return h > reach_ ? h - reach_ : 0; }

    // Block `index` as 2 * kFrames doubles.  False if it isn't there (any more).
    bool     read(uint64_t index, double *iq, BandMark *mark) const;
    BandMark mark(uint64_t index) const;            // all zero if it isn't there

private:
    friend class BandHistory;
    static constexpr int kWords = kFrames * 6 / 8;  // 6 bytes a frame
    struct Block {
        std::atomic<uint64_t> seq{0};               // index + 1; 0 while being written
        std::atomic<int64_t>  center{0}, dial{0}, utcMs{0};
        std::atomic<int>      mode{-1};
        std::array<std::atomic<uint64_t>, kWords> data{};
    };
    void write(const std::array<uint64_t, kWords> &words, const BandMark &mark);   // IQ thread
    bool markOf(const Block &b, uint64_t index, BandMark *mark) const;

    const uint64_t        id_;
    int                   rate_;
    uint64_t              reach_;
    std::vector<Block>    blocks_;
    std::atomic<uint64_t> head_{0};
};

class BandHistory {
public:
    static constexpr int kReachSec = 180;
    static constexpr int kSpareSec = 15;

    ~BandHistory() { stop(); }

    // Starts afresh at this rate.
    void start(int rate, int reachSec = kReachSec, int spareSec = kSpareSec);
    void stop();
    std::shared_ptr<const BandRing> ring() const { return ring_; }

    // The IQ thread: n interleaved frames, and where the radio is now.
    void feed(int n, const double *iq, const BandMark &now);

private:
    void swapIn(std::shared_ptr<BandRing> ring);

    std::shared_ptr<BandRing> ring_;                // the main thread's
    std::atomic<BandRing *>   live_{nullptr};       // what feed() writes to
    std::atomic<bool>         feeding_{false};

    // The IQ thread's own: the block being filled.
    // By id, as a new ring can be where the old one was in memory.
    uint64_t  filling_ = 0;
    int       filled_  = 0;
    BandMark  mark_;
    std::array<uint64_t, BandRing::kWords> words_{};
};

} // namespace lyra::recorder
