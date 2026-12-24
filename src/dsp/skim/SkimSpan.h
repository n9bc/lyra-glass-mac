// Lyra — CW Skim: the skim span (see CONTEXT.md).
//
// The part of the current band's CW segment that RX1's IQ covers right now:
// the receiver's usable span (the middle 90% of the IQ rate) intersected with
// the band plan's CW segment that the receiver centre is in or overlaps.
// Empty when the receiver doesn't reach any CW segment.
#pragma once
#include <algorithm>
#include <optional>
#include <vector>

namespace lyra::dsp::skim {

struct Segment { double lowHz = 0, highHz = 0; };

inline std::optional<Segment> skimSpan(double rxCentreHz, double iqRate,
                                       const std::vector<Segment>& cwSegments) {
    const double half = 0.45 * iqRate;
    const double lo = rxCentreHz - half, hi = rxCentreHz + half;
    std::optional<Segment> best;
    for (const Segment& s : cwSegments) {
        const double a = std::max(lo, s.lowHz), b = std::min(hi, s.highHz);
        if (b <= a) continue;
        if (!best || b - a > best->highHz - best->lowHz) best = Segment{a, b};
    }
    return best;
}

}  // namespace lyra::dsp::skim
