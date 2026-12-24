// Lyra — what a band replay plays: the last three minutes (HistorySource) or
// a saved file (FileSource).  Both are timelines counted in frames, can be
// moved about while they play, and tell where the radio was at any point.
//
// read() is IqTap's player thread; seek(), position(), markAt() and the
// limits may be called from any thread.  A source never ends the playback by
// itself: past its end it plays silence, so that the radio's IQ can't come
// through before the live settings are back.
//
// Qt-free interface (scratch/test_band_source.cpp).

#pragma once

#include "recorder/BandHistory.h"
#include "recorder/IqSource.h"
#include "recorder/IqTap.h"

#include <atomic>
#include <cstdint>
#include <functional>
#include <limits>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace lyra::recorder {

class BandSource : public IqSource {
public:
    // Set both before playing; they run on the player thread.
    // The centre is now this one: at the start and at each change, before
    // the first frames that need it.
    std::function<void(const BandMark &)> onCentre;
    // The end was reached (once, until the next seek).
    std::function<void()> onEnded;

    int  read(double *out, int maxFrames) final;
    bool rewind() final { seek(begin()); return true; }

    void     seek(uint64_t frame) { seek_.store(frame); }
    uint64_t position() const {
        const uint64_t s = seek_.load();
        return s != kNone ? s : pos_.load();
    }

    virtual uint64_t begin() const = 0;             // the frames on offer
    virtual uint64_t end() const = 0;
    // Where the radio was at this frame, and when.
    virtual BandMark markAt(uint64_t frame) const = 0;

protected:
    // Frames from *pos on, which it may move first.  0 = none there.
    virtual int  fetch(uint64_t *pos, double *out, int maxFrames, int64_t *centerHz) = 0;
    virtual bool finite() const = 0;                // no more will ever come

private:
    static constexpr uint64_t kNone = std::numeric_limits<uint64_t>::max();
    std::atomic<uint64_t> seek_{kNone};
    std::atomic<uint64_t> pos_{0};
    int64_t center_ = std::numeric_limits<int64_t>::min();
    bool    ended_  = false;
};

class HistorySource : public BandSource {
public:
    explicit HistorySource(std::shared_ptr<const BandRing> ring)
        : ring_(std::move(ring)), block_(size_t(2 * BandRing::kFrames)) {}

    int      sampleRate() const override { return ring_->rate(); }
    uint64_t begin() const override { return ring_->oldest() * BandRing::kFrames; }
    uint64_t end() const override { return ring_->head() * BandRing::kFrames; }
    BandMark markAt(uint64_t frame) const override;

protected:
    int  fetch(uint64_t *pos, double *out, int maxFrames, int64_t *centerHz) override;
    bool finite() const override { return false; }

private:
    std::shared_ptr<const BandRing> ring_;
    std::vector<double> block_;                     // the one being played
    uint64_t            index_ = std::numeric_limits<uint64_t>::max();
    BandMark            mark_;
};

class FileSource : public BandSource {
public:
    // A recording of Lyra's, or another program's IQ WAV with a centre in its
    // name or header.  Null, with a sentence for the operator, if it can't
    // be replayed.
    static std::shared_ptr<FileSource> open(const std::string &path, std::string *error);

    int      sampleRate() const override { return reader_.sampleRate(); }
    uint64_t begin() const override { return 0; }
    uint64_t end() const override { return reader_.frames(); }
    BandMark markAt(uint64_t frame) const override;

protected:
    int  fetch(uint64_t *pos, double *out, int maxFrames, int64_t *centerHz) override;
    bool finite() const override { return true; }

private:
    IqWavReader reader_;
    std::vector<std::pair<uint64_t, BandMark>> marks_;   // by frame; one at 0
    uint64_t readerPos_ = 0;
    bool     mirrored_  = false;    // the usual sense, not the HL2's
};

// Rates RX1 can run at.
bool bandRateOk(int rate);

} // namespace lyra::recorder
