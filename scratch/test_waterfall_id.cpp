// Waterfall ID raster and render (src/dsp/WaterfallId*), Qt-free.
//   ctest --test-dir build -R waterfall_id
//
// The raster is drawn with Core Text now, not QPainter, so it can't match
// the old Qt pixels exactly.  These checks pin what the waterfall needs:
// the capitals fill the row height, the width stays close to the Qt-era
// raster (116 columns for "N9BC" at 48 rows), letters keep a visible gap,
// and blank text renders nothing so the caller never keys.

#include "dsp/WaterfallId.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>

using lyra::dsp::WaterfallId;
using lyra::dsp::WaterfallIdParams;

static int failures = 0;
#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__,   \
                         #cond);                                           \
            ++failures;                                                    \
        }                                                                  \
    } while (0)

static void dump(const std::vector<std::uint64_t> &cols, int rows)
{
    for (int y = 0; y < rows; ++y) {
        for (auto m : cols)
            std::fputc(((m >> y) & 1u) ? '#' : '.', stderr);
        std::fputc('\n', stderr);
    }
}

int main()
{
    // Blank text: nothing to paint, so nothing to key.
    CHECK(WaterfallId::rasterColumns("", 48).empty());
    CHECK(WaterfallId::rasterColumns("   ", 48).empty());
    CHECK(WaterfallId::render("  ", WaterfallIdParams{}).empty());

    const int rows = 48;
    const auto cols = WaterfallId::rasterColumns("N9BC", rows);

    // Width: within 20 % of the Qt-era 116 columns, so the call still
    // spans the band at the same scale.
    CHECK(cols.size() >= 93 && cols.size() <= 139);

    // Trimmed: the first and last columns carry ink.
    CHECK(!cols.empty() && cols.front() != 0 && cols.back() != 0);

    // Everything fits in `rows` bits, and the capitals fill the height:
    // ink reaches the top two rows and the bottom two rows.
    std::uint64_t all = 0;
    for (auto m : cols)
        all |= m;
    CHECK((all >> rows) == 0);
    CHECK((all & 0x3u) != 0);
    CHECK(((all >> (rows - 2)) & 0x3u) != 0);

    // Hard 1-bit edges are a given (masks are bits); letters are apart:
    // at least three runs of blank columns inside the four-letter call.
    int gaps = 0;
    for (size_t i = 1; i < cols.size(); ++i)
        if (cols[i] == 0 && cols[i - 1] != 0)
            ++gaps;
    CHECK(gaps >= 3);

    // Rows clamp to 1..64.
    const auto tall = WaterfallId::rasterColumns("N9BC", 200);
    std::uint64_t tallAll = 0;
    for (auto m : tall)
        tallAll |= m;
    CHECK(!tall.empty() && (tallAll >> 63) != 0);

    // Render: rows × step of audio, inside [-1, 1], not silent.
    WaterfallIdParams p;
    const auto buf = WaterfallId::render("N9BC", p);
    const size_t spr = static_cast<size_t>(p.sampleRate * p.stepMs / 1000.0 + 0.5);
    CHECK(buf.size() == static_cast<size_t>(p.rows) * spr);
    float peak = 0.0f;
    for (float v : buf) {
        CHECK(v >= -1.0f && v <= 1.0f);
        peak = std::max(peak, std::abs(v));
    }
    CHECK(peak > 0.001f);

    if (failures) {
        dump(cols, rows);
        std::fprintf(stderr, "%d failure(s); N9BC cols=%zu\n", failures,
                     cols.size());
        return 1;
    }
    std::printf("waterfall_id: ok (N9BC %zu columns)\n", cols.size());
    return 0;
}
