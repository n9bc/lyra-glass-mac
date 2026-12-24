// Lyra — BandSource (see BandSource.h).

#include "recorder/BandSource.h"
#include "recorder/BandFiles.h"

#include <algorithm>
#include <cmath>

namespace lyra::recorder {

bool bandRateOk(int rate) { return rate == 96000 || rate == 192000 || rate == 384000; }

int BandSource::read(double *out, int maxFrames) {
    if (maxFrames <= 0) return 0;
    uint64_t pos = pos_.load();
    // Taken before it is cleared, so position() never shows the old place.
    if (uint64_t s = seek_.load(); s != kNone) {
        pos = s;
        pos_.store(pos);
        seek_.compare_exchange_strong(s, kNone);    // unless there is a newer one
        ended_ = false;
    }
    int64_t center = 0;
    const int n = fetch(&pos, out, maxFrames, &center);
    if (n <= 0) {
        pos_.store(pos);
        std::fill_n(out, 2 * size_t(maxFrames), 0.0);
        if (finite() && !ended_) {
            ended_ = true;
            if (onEnded) onEnded();
        }
        return maxFrames;
    }
    if (center != center_) {
        center_ = center;
        if (onCentre) onCentre(markAt(pos));
    }
    pos_.store(pos + uint64_t(n));
    return n;
}

// ---------------------------------------------------------------- history

int HistorySource::fetch(uint64_t *pos, double *out, int maxFrames, int64_t *centerHz) {
    constexpr uint64_t F = BandRing::kFrames;
    *pos = std::min(*pos, end());
    if (*pos == end()) return 0;
    if (*pos / F != index_) {
        index_ = *pos / F;
        // Overtaken by the radio: on from the oldest there is.  The spare
        // seconds behind it make a second miss impossible in practice.
        if (!ring_->read(index_, block_.data(), &mark_)) {
            *pos   = begin();
            index_ = *pos / F;
            if (!ring_->read(index_, block_.data(), &mark_)) {
                index_ = std::numeric_limits<uint64_t>::max();
                return 0;
            }
        }
    }
    const uint64_t at = *pos % F;
    const int n = int(std::min<uint64_t>(uint64_t(maxFrames), F - at));
    std::copy_n(block_.data() + 2 * at, 2 * size_t(n), out);
    *centerHz = mark_.centerHz;
    return n;
}

BandMark HistorySource::markAt(uint64_t frame) const {
    constexpr uint64_t F = BandRing::kFrames;
    const uint64_t head = ring_->head();
    if (head == 0) return {};
    const uint64_t block = std::min(frame / F, head - 1);
    BandMark m = ring_->mark(block);
    m.utcMs += int64_t(std::min(frame, head * F) - block * F) * 1000 / ring_->rate();
    return m;
}

// ---------------------------------------------------------------- file

std::shared_ptr<FileSource> FileSource::open(const std::string &path, std::string *error) {
    auto fail = [&](std::string why) {
        if (error) *error = std::move(why);
        return std::shared_ptr<FileSource>();
    };
    auto f = std::make_shared<FileSource>();
    std::string why;
    if (!f->reader_.open(path, &why)) return fail("This file can't be replayed: " + why + ".");
    const int rate = f->reader_.sampleRate();
    if (!bandRateOk(rate))
        return fail("This recording is " + std::to_string(rate / 1000) +
                    " kHz wide. Lyra can replay 96, 192 and 384 kHz.");
    if (f->reader_.frames() == 0) return fail("This recording is empty.");
    if (!readBandMarks(path, &f->marks_, &f->mirrored_))
        return fail("The file doesn't say which frequency it was recorded on.");
    return f;
}

int FileSource::fetch(uint64_t *pos, double *out, int maxFrames, int64_t *centerHz) {
    *pos = std::min(*pos, end());
    if (*pos != readerPos_ && !reader_.seek(*pos)) return 0;
    readerPos_ = *pos;
    // The next mark starts a block of its own.
    auto next = std::upper_bound(marks_.begin(), marks_.end(), *pos,
                                 [](uint64_t p, const auto &m) { return p < m.first; });
    if (next != marks_.end())
        maxFrames = int(std::min<uint64_t>(uint64_t(maxFrames), next->first - *pos));
    const int n = reader_.read(out, maxFrames);
    readerPos_ += uint64_t(n);
    for (int i = 0; i < n; ++i) {
        // Another program's file can hold anything, and one NaN would stay in
        // the DSP's filters after the replay.
        for (int j = 2 * i; j < 2 * i + 2; ++j)
            out[j] = std::isfinite(out[j]) ? std::clamp(out[j], -1.0, 1.0) : 0.0;
        if (mirrored_) out[2 * i + 1] = -out[2 * i + 1];
    }
    *centerHz = std::prev(next)->second.centerHz;
    return n;
}

BandMark FileSource::markAt(uint64_t frame) const {
    frame = std::min(frame, end());
    const auto next = std::upper_bound(marks_.begin(), marks_.end(), frame,
                                       [](uint64_t p, const auto &m) { return p < m.first; });
    const auto &[from, mark] = *std::prev(next);
    BandMark m = mark;
    if (m.utcMs > 0) m.utcMs += int64_t(frame - from) * 1000 / sampleRate();
    return m;
}

} // namespace lyra::recorder
