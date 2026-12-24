// Lyra — BandHistory (see BandHistory.h).

#include "recorder/BandHistory.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <thread>

namespace lyra::recorder {

namespace {
constexpr const char *kModes[] = {"LSB", "USB", "DSB", "CWL", "CWU", "FM",
                                  "AM", "DIGU", "SPEC", "DIGL", "SAM", "DRM"};
constexpr double kFull = 8388608.0;                 // 2^23

void pack24(uint8_t *p, double v) {
    const auto s = uint32_t(int32_t(std::clamp(std::lrint(v * kFull), -8388608L, 8388607L)));
    p[0] = uint8_t(s);
    p[1] = uint8_t(s >> 8);
    p[2] = uint8_t(s >> 16);
}
double unpack24(const uint8_t *p) {
    const uint32_t top = (uint32_t(p[0]) << 8) | (uint32_t(p[1]) << 16) | (uint32_t(p[2]) << 24);
    return double(int32_t(top) >> 8) / kFull;
}

uint64_t nextRingId() {
    static std::atomic<uint64_t> last{0};
    return ++last;
}
} // namespace

int bandModeIndex(std::string_view name) {
    for (int i = 0; i < int(std::size(kModes)); ++i)
        if (name == kModes[i]) return i;
    return -1;
}

std::string bandModeName(int index) {
    return index >= 0 && index < int(std::size(kModes)) ? kModes[index] : "";
}

BandRing::BandRing(int rate, int reachSec, int spareSec)
    : id_(nextRingId()),
      rate_(rate),
      reach_((uint64_t(rate) * uint64_t(reachSec) + kFrames - 1) / kFrames),
      // Written once here, so that no page is first touched on the IQ thread.
      blocks_(size_t(reach_ + (uint64_t(rate) * uint64_t(spareSec) + kFrames - 1) / kFrames)) {}

// The sequence number is cleared before the first new word can be seen, and set
// after the last: a reader that saw any of them also sees the number change.
void BandRing::write(const std::array<uint64_t, kWords> &words, const BandMark &mark) {
    const uint64_t index = head_.load(std::memory_order_relaxed);
    Block &b = blocks_[size_t(index % blocks_.size())];
    b.seq.store(0, std::memory_order_relaxed);
    // Release on each store keeps it after the clear above.
    b.center.store(mark.centerHz, std::memory_order_release);
    b.dial.store(mark.dialHz, std::memory_order_release);
    b.utcMs.store(mark.utcMs, std::memory_order_release);
    b.mode.store(mark.mode, std::memory_order_release);
    for (size_t i = 0; i < words.size(); ++i) b.data[i].store(words[i], std::memory_order_release);
    b.seq.store(index + 1, std::memory_order_release);
    head_.store(index + 1, std::memory_order_release);
}

bool BandRing::markOf(const Block &b, uint64_t index, BandMark *mark) const {
    if (b.seq.load(std::memory_order_acquire) != index + 1) return false;
    mark->centerHz = b.center.load(std::memory_order_acquire);
    mark->dialHz   = b.dial.load(std::memory_order_acquire);
    mark->utcMs    = b.utcMs.load(std::memory_order_acquire);
    mark->mode     = b.mode.load(std::memory_order_acquire);
    return b.seq.load(std::memory_order_relaxed) == index + 1;
}

BandMark BandRing::mark(uint64_t index) const {
    BandMark m;
    return markOf(blocks_[size_t(index % blocks_.size())], index, &m) ? m : BandMark{};
}

bool BandRing::read(uint64_t index, double *iq, BandMark *mark) const {
    const Block &b = blocks_[size_t(index % blocks_.size())];
    if (!markOf(b, index, mark)) return false;
    std::array<uint64_t, kWords> words;
    // Acquire on each load keeps the check below after them.
    for (size_t i = 0; i < words.size(); ++i) words[i] = b.data[i].load(std::memory_order_acquire);
    if (b.seq.load(std::memory_order_relaxed) != index + 1) return false;
    uint8_t bytes[sizeof words];
    std::memcpy(bytes, words.data(), sizeof bytes);
    for (int i = 0; i < 2 * kFrames; ++i) iq[i] = unpack24(bytes + 3 * i);
    return true;
}

void BandHistory::start(int rate, int reachSec, int spareSec) {
    swapIn(rate > 0 ? std::make_shared<BandRing>(rate, reachSec, spareSec) : nullptr);
}

void BandHistory::stop() { swapIn(nullptr); }

// The old ring is let go only once feed() can no longer be inside it.  feed()
// never waits; this does, for one datagram at most.
void BandHistory::swapIn(std::shared_ptr<BandRing> ring) {
    live_.store(ring.get(), std::memory_order_seq_cst);
    while (feeding_.load(std::memory_order_seq_cst)) std::this_thread::yield();
    ring_ = std::move(ring);
}

void BandHistory::feed(int n, const double *iq, const BandMark &now) {
    feeding_.store(true, std::memory_order_seq_cst);
    BandRing *ring = live_.load(std::memory_order_seq_cst);
    if (const uint64_t id = ring ? ring->id() : 0; id != filling_) {
        filling_ = id;
        filled_  = 0;
    }
    if (ring && iq) {
        auto *bytes = reinterpret_cast<uint8_t *>(words_.data());
        for (int i = 0; i < n; ++i) {
            if (filled_ == 0) mark_ = now;
            pack24(bytes + 6 * filled_, iq[2 * i]);
            pack24(bytes + 6 * filled_ + 3, iq[2 * i + 1]);
            if (++filled_ == BandRing::kFrames) {
                ring->write(words_, mark_);
                filled_ = 0;
            }
        }
    }
    feeding_.store(false, std::memory_order_seq_cst);
}

} // namespace lyra::recorder
