// Lyra — #175 TX Waterfall callsign ID: raster generator (increment 1).
// See WaterfallId.h.  The text raster is in WaterfallIdRaster.mm (Core Text).

#include "dsp/WaterfallId.h"

#include <algorithm>
#include <cmath>


namespace lyra::dsp {

namespace {
constexpr double kTwoPi = 6.283185307179586476925286766559;
constexpr double kPi    = 3.141592653589793238462643383279;   // MSVC: no M_PI
}

std::vector<float> WaterfallId::render(std::string_view text,
                                       const WaterfallIdParams &p)
{
    std::vector<float> out;
    const int timeSteps = std::clamp(p.rows, 1, 64);   // image HEIGHT = time
    if (p.sampleRate <= 0.0 || p.bandHighHz <= p.bandLowHz)
        return out;

    // Rasterise the call UPRIGHT, then reinterpret its axes for a waterfall:
    // image COLUMN x → frequency (reading direction, spread low→high across
    // the band); image ROW y → time.  rasterColumns(text, timeSteps) returns
    // one mask per image column (x = frequency bin), bit y = pixel(x,y) on.
    const std::vector<std::uint64_t> cols = rasterColumns(text, timeSteps);
    if (cols.empty())
        return out;
    const int W = static_cast<int>(cols.size());        // frequency bins (text width)

    const int spr = std::max(
        1, static_cast<int>(std::lround(p.sampleRate * p.stepMs / 1000.0)));  // samples / time-step
    const size_t total = static_cast<size_t>(timeSteps) * static_cast<size_t>(spr);
    out.assign(total, 0.0f);

    // Column x → frequency: text-left → LOW frequency (left of the band),
    // i.e. the straight (forward) sense.  Orientation pinned by elimination
    // on the N8SDR HL2+ waterfall 2026-06-22: of the four flip combos, only
    // {frequency FORWARD, time REVERSED} was untried after the other three
    // each read wrong — so this is it.
    std::vector<double> freq(static_cast<size_t>(W));
    for (int x = 0; x < W; ++x) {
        const double t = (W == 1) ? 0.5
                                  : static_cast<double>(x) / (W - 1);
        // LSB pre-mirror: lay the call high→low audio so the DIGL audio↔RF
        // flip lands it upright on the RX waterfall (USB keeps low→high).
        const double u = p.reverseFreq ? (1.0 - t) : t;
        freq[static_cast<size_t>(x)] =
            p.bandLowHz + (p.bandHighHz - p.bandLowHz) * u;
    }

    std::vector<double> phase(static_cast<size_t>(W), 0.0);
    std::vector<double> gain(static_cast<size_t>(W), 0.0);   // slewed 0..1 per bin
    const double slew = 1.0 /
        std::max(1.0, p.sampleRate * p.rampMs / 1000.0);

    for (size_t n = 0; n < total; ++n) {
        // Time axis: emit rasterised rows BOTTOM→TOP (yrow = last - ts) —
        // the time-reversed sense.  Paired with forward frequency this is
        // the by-elimination correct orientation (see the freq comment).
        const int ts   = static_cast<int>(n / static_cast<size_t>(spr));
        const int yrow = (timeSteps - 1) - ts;
        double acc    = 0.0;
        int    active = 0;
        for (int x = 0; x < W; ++x) {
            const double target =
                ((cols[static_cast<size_t>(x)] >> yrow) & 1ull) ? 1.0 : 0.0;
            double &g = gain[static_cast<size_t>(x)];
            g += std::clamp(target - g, -slew, slew);
            double &ph = phase[static_cast<size_t>(x)];
            ph += kTwoPi * freq[static_cast<size_t>(x)] / p.sampleRate;
            if (ph >= kTwoPi)
                ph -= kTwoPi;
            if (g > 0.0)
                acc += g * std::sin(ph);
            if (target > 0.5)
                ++active;
        }
        // A horizontal letter stroke lights many adjacent bins at once;
        // normalise by sqrt(active) so the crest factor stays bounded (no
        // hard clip → no ALC slam) while keeping per-bin brightness usable.
        const double norm = std::sqrt(static_cast<double>(std::max(1, active)));
        out[n] = static_cast<float>(std::clamp(p.level * acc / norm, -1.0, 1.0));
    }

    // Raised-cosine lead-in / lead-out so the whole burst keys cleanly.
    const int fade = std::min<int>(
        static_cast<int>(total / 2),
        std::max(1, static_cast<int>(std::lround(p.sampleRate * p.rampMs / 1000.0))));
    for (int i = 0; i < fade; ++i) {
        const double w = 0.5 * (1.0 - std::cos(kPi * i / fade));
        out[static_cast<size_t>(i)] *= static_cast<float>(w);
        out[total - 1 - static_cast<size_t>(i)] *= static_cast<float>(w);
    }
    return out;
}

} // namespace lyra::dsp
