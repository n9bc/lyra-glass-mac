#include "dsp/skim/SkimWaterfall.h"

#include <algorithm>
#include <cmath>

namespace lyra::dsp::skim {

namespace {
constexpr double kUsableFrac = 0.45;      // ignore the outer edges of the IQ, as the finder does
// The most a clean 5 ms edge leaves beside its line, 15 to 38 WPM, against the
// line's peak in the frame and the two around it (98 % of frames): -15 dB at
// 47 Hz, -21 at 94, -27 at 141, -36 at 200, -43 at 234.
constexpr double kSkirtDb      = -8.5;
constexpr double kSkirtDbPerHz = -0.14;
constexpr double kSkirtHz      = 400.0;
constexpr int    kLineBins     = 1;       // the line itself: its bin and one each side
constexpr float  kLineSnr      = 10.f;    // a line this far (as power) over the noise has a skirt to take off
// What a line's other side answers for: twice the strongest bin within two of
// the same distance, less what may be noise.  With less, some of the flare
// stays, or a station beside the line gets a faint twin on its other side.
constexpr int    kMirrorBins   = 2;
constexpr float  kMirrorGain   = 2.f;
constexpr float  kMirrorNoise  = 4.f;
// A line holds steady when its power in the frame and the two around it differs
// by no more than noise beside it would make it: this many times the root of it.
constexpr float  kSteady       = 4.f;
// The noise floor is the median of at least this many bins (6 kHz), so that the
// stations of a span of a few dozen do not pass for it.
constexpr int    kNoiseBins    = 512;

int fftSizeFor(double rate) { int n = 1; while (n < rate / 12.0) n <<= 1; return n; }
}  // namespace

SkimWaterfall::SkimWaterfall(double iqRate) : rate_(iqRate), fft_(fftSizeFor(iqRate)) {
    const int n = fft_.size();
    window_.resize(size_t(n));
    for (int i = 0; i < n; ++i) window_[size_t(i)] = float(0.5 - 0.5 * std::cos(2 * M_PI * i / n));
    work_.resize(size_t(n));
    const double df = rate_ / n;
    for (int d = 0; d * df <= kSkirtHz; ++d) {
        // The window's own: what it leaves of a tone up to half a bin nearer, twice over.
        const double x = std::max(d - 0.5, 0.5), w = std::sin(M_PI * x) / (M_PI * x * (1 - x * x));
        steadySkirt_.push_back(d <= kLineBins ? 0.f : float(2 * w * w));
        skirt_.push_back(d <= kLineBins ? 0.f : float(std::pow(10.0, (kSkirtDb + kSkirtDbPerHz * d * df) / 10)));
    }
    setColumnsPerSecond(2);
}

void SkimWaterfall::setSpan(double centreHz, double lowHz, double highHz) {
    const double df = rate_ / fft_.size(), usable = kUsableFrac * rate_;
    const int lo = int(std::floor(std::max(lowHz - centreHz, -usable) / df));
    const int hi = std::max(lo, int(std::ceil(std::min(highHz - centreHz, usable) / df)));
    const int side = std::max(int(skirt_.size()), (kNoiseBins - (hi - lo + 1) + 1) / 2);
    const int first = std::min(lo, int(std::ceil(-usable / df))), last = std::max(hi, int(std::floor(usable / df)));
    int from = std::max(first, lo - side), to = std::min(last, hi + side);
    // What one side is short of, at the edge of the band, the other makes up.
    to = std::min(last, std::max(to, from + kNoiseBins - 1));
    from = std::max(first, std::min(from, to - kNoiseBins + 1));
    const int bins = to - from + 1;
    const double moved = centreHz - centreHz_;
    const double shift = std::round(moved / df) + from - binLo_;    // of what is under way, in bins
    const bool goesOn = bins_ > 0 && std::fabs(shift) < std::min(bins, bins_) / 2;
    centreHz_ = centreHz;
    binLo_ = from;
    bins_ = bins;
    first_ = lo - from;
    drawn_ = hi - lo + 1;
    if (!goesOn) { gap(); return; }

    if (moved != 0) {
        // The same signals as the new centre has them, joining on in phase.
        const double turn = -2 * M_PI * moved / rate_;
        const std::ptrdiff_t end = std::ptrdiff_t(pending_.size());
        for (std::ptrdiff_t i = 0; i < end; ++i)
            pending_[size_t(i)] *= std::polar(1.f, float(std::fmod(turn * double(i - end), 2 * M_PI)));
    }
    // Bins that were outside begin at the noise.
    auto rebase = [&](auto& v, auto noise) {
        std::remove_reference_t<decltype(v)> old(size_t(bins), noise);
        old.swap(v);
        for (int i = 0; i < bins; ++i) {
            const int j = i + int(shift);
            if (j >= 0 && j < int(old.size())) v[size_t(i)] = old[size_t(j)];
        }
    };
    for (auto* v : {&prev_, &cur_, &next_}) rebase(*v, 1.f);
    rebase(sum_, double(summed_));
}

void SkimWaterfall::setColumnsPerSecond(double perSecond) {
    const double column = rate_ / std::clamp(perSecond, kMinColumnsPerSecond, kMaxColumnsPerSecond);
    const int frames = std::max(1, int(std::ceil(column / (fft_.size() / 2))));
    if (frames == framesPerColumn_ && column / frames == hop_) return;
    framesPerColumn_ = frames;
    hop_ = column / frames;
}

void SkimWaterfall::gap() {
    pending_.clear();
    nextAt_ = 0;
    held_ = 0;
    summed_ = 0;
    sum_.assign(size_t(bins_), 0.0);
}

void SkimWaterfall::feed(const std::complex<float>* iq, int n, const std::function<void(SkimColumn&&)>& onColumn) {
    if (bins_ == 0) return;
    pending_.insert(pending_.end(), iq, iq + n);
    while (size_t(nextAt_) + size_t(fft_.size()) <= pending_.size()) {
        analyseFrame(pending_.data() + size_t(nextAt_));
        nextAt_ += hop_;
        if (held_ < 3) continue;
        addFrame();
        if (++summed_ < framesPerColumn_) continue;
        SkimColumn c;
        c.binHz = rate_ / fft_.size();
        c.lowHz = centreHz_ + (binLo_ + first_) * c.binHz;
        c.db.resize(size_t(drawn_));
        for (size_t i = 0; i < c.db.size(); ++i)
            c.db[i] = 10.f * std::log10(float(sum_[size_t(first_) + i] / summed_) + 1e-6f);
        std::fill(sum_.begin(), sum_.end(), 0.0);
        summed_ = 0;
        onColumn(std::move(c));
    }
    const size_t used = std::min(pending_.size(), size_t(nextAt_));
    pending_.erase(pending_.begin(), pending_.begin() + long(used));
    nextAt_ -= double(used);
}

void SkimWaterfall::analyseFrame(const std::complex<float>* x) {
    const int N = fft_.size();
    for (int i = 0; i < N; ++i) work_[size_t(i)] = x[i] * window_[size_t(i)];
    fft_.run(work_.data());
    prev_.swap(cur_);
    cur_.swap(next_);
    prevNoise_ = curNoise_;
    curNoise_ = nextNoise_;
    next_.resize(size_t(bins_));
    for (int i = 0; i < bins_; ++i) next_[size_t(i)] = std::norm(work_[size_t((binLo_ + i + N) % N)]);
    // The noise floor: the mean of noise whose median this is.
    sorted_ = next_;
    const auto middle = sorted_.begin() + bins_ / 2;
    std::nth_element(sorted_.begin(), middle, sorted_.end());
    nextNoise_ = *middle / 0.693f + 1e-30f;
    for (float& p : next_) p /= nextNoise_;
    held_ = std::min(held_ + 1, 3);
}

// The line at bin i is as strong in the frames either side of cur_: it is not
// being keyed, and has only the window's skirt.
bool SkimWaterfall::steady(size_t i) const {
    // As received: the noise floor is not known as closely as a strong line.
    auto level = [i](const std::vector<float>& f, float noise) { return (f[i - 1] + f[i] + f[i + 1]) * noise; };
    const auto [lo, hi] = std::minmax({level(prev_, prevNoise_), level(cur_, curNoise_), level(next_, nextNoise_)});
    return hi - lo < kSteady * std::sqrt(hi * curNoise_);
}

void SkimWaterfall::addFrame() {
    const size_t n = size_t(bins_);
    // A frame that only catches the edge of an element has more skirt than
    // line, so a line counts at its strongest of this frame and its neighbours.
    top_.resize(n);
    for (size_t i = 0; i < n; ++i) top_[i] = std::max({prev_[i], cur_[i], next_[i]});
    // The most that keying can have put `d` bins to one side (-1 or 1) of a
    // line, as told from its other side: the strongest of the bins there, as a
    // station among them can also take from the skirt.  Never the line's peak,
    // but two bins out the bin beside it counts, so there the skirt comes off
    // whole: a line between two bins leans to one side, and would be drawn a
    // bin wider for no station gained.
    auto mirror = [&](size_t line, int d, int side) {
        float p = 0;
        for (int k = std::max(d - kMirrorBins, std::min(d - 1, 2 * kLineBins + 1)); k <= d + kMirrorBins; ++k) {
            const long j = long(line) - side * k;
            if (j >= 0 && j < long(n)) p = std::max(p, cur_[size_t(j)]);
        }
        return kMirrorGain * p - kMirrorNoise;
    };
    explained_.assign(n, 0.f);
    for (size_t i = 1; i + 1 < n; ++i) {
        const float p = top_[i];
        if (p < kLineSnr || p < top_[i - 1] || p < top_[i + 1]) continue;
        const auto& skirt = steady(i) ? steadySkirt_ : skirt_;
        for (int d = kLineBins + 1; d < int(skirt.size()); ++d) {
            const float e = p * skirt[size_t(d)];
            if (e < 0.1f) break;
            for (int side : {-1, 1}) {
                const long j = long(i) + side * d;
                if (j >= 0 && j < long(n)) explained_[size_t(j)] = std::max(explained_[size_t(j)], std::min(e, mirror(i, d, side)));
            }
        }
    }
    for (size_t i = 0; i < n; ++i) {
        const float p = cur_[i], e = explained_[i];
        // Down to the noise, never below it.
        sum_[i] += e > 0 ? std::max(p - e, std::min(p, 1.f)) : p;
    }
}

}  // namespace lyra::dsp::skim
