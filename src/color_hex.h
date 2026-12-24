#pragma once
// Qt-free colour helpers for "#rrggbb" / "#aarrggbb" strings.
//
// These replace the few QColor calls the engine made (the spot store's
// colour modes), so the engine no longer needs Qt Gui.  hsvToHex follows
// QColor's own HSV->RGB arithmetic (16-bit channels, float math, then a rounded / 257) so the
// results match QColor::fromHsv(h, s, v).name() exactly; the unit test
// (scratch/test_color_hex.cpp) pins that against values QColor produced.

#include <cctype>
#include <cstdint>
#include <cstdio>
#include <optional>
#include <string>
#include <string_view>

namespace lyra::color {

// "#aarrggbb" for a packed 0xAARRGGBB value (QColor::HexArgb format).
inline std::string argbToHex(uint32_t argb)
{
    char buf[10];
    std::snprintf(buf, sizeof buf, "#%08x", static_cast<unsigned>(argb));
    return buf;
}

// "#rrggbb" for h in [0, 359] degrees, s and v in [0, 255]; same rounding
// as QColor::fromHsv(h, s, v).name().
inline std::string hsvToHex(int h, int s, int v)
{
    // QColor stores hue in centi-degrees and s/v widened to 16 bits.
    const int hue = ((h % 360) + 360) % 360 * 100;
    const float sat = (s * 0x101) / 65535.0f;
    const float val = (v * 0x101) / 65535.0f;
    const float hh = hue / 6000.0f;
    const int i = static_cast<int>(hh);
    const float f = hh - i;
    const float p = val * (1.0f - sat);
    float r = 0, g = 0, b = 0;
    if (i & 1) {
        const float q = val * (1.0f - sat * f);
        switch (i) {
        case 1: r = q;   g = val; b = p;   break;
        case 3: r = p;   g = q;   b = val; break;
        case 5: r = val; g = p;   b = q;   break;
        }
    } else {
        const float t = val * (1.0f - sat * (1.0f - f));
        switch (i) {
        case 0: r = val; g = t;   b = p;   break;
        case 2: r = p;   g = val; b = t;   break;
        case 4: r = t;   g = p;   b = val; break;
        }
    }
    auto to8 = [](float c) {
        const int x = static_cast<int>(c * 65535.0f + 0.5f);   // qRound
        return (x + 128 - ((x + 128) >> 8)) >> 8;               // qt_div_257
    };
    char buf[8];
    std::snprintf(buf, sizeof buf, "#%02x%02x%02x", to8(r), to8(g), to8(b));
    return buf;
}

// The eight lower-case hex digits "aarrggbb" of "#rgb", "#rrggbb" or
// "#aarrggbb" (opaque alpha added for the short forms), or nullopt for
// anything else.  Named colours ("cyan") are not supported: every caller
// stores hex.
inline std::optional<std::string> argbDigits(std::string_view s)
{
    if (s.empty() || s.front() != '#') return std::nullopt;
    s.remove_prefix(1);
    for (char c : s)
        if (!std::isxdigit(static_cast<unsigned char>(c))) return std::nullopt;
    std::string digits;
    if (s.size() == 3) {
        digits = "ff";
        for (char c : s) { digits += c; digits += c; }
    } else if (s.size() == 6) {
        digits = "ff" + std::string(s);
    } else if (s.size() == 8) {
        digits = std::string(s);
    } else {
        return std::nullopt;
    }
    for (char &c : digits) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return digits;
}

// Parse "#rgb", "#rrggbb" or "#aarrggbb" and return it as "#aarrggbb".
// Anything else gives "#ff000000", which is what an invalid QColor's
// name(QColor::HexArgb) returns.
inline std::string normalizeToArgbHex(std::string_view s)
{
    const auto d = argbDigits(s);
    return d ? "#" + *d : std::string("#ff000000");
}

// The opaque 0xRRGGBB value (alpha dropped), as QColor(hex).rgb() & 0xFFFFFF
// gave; nullopt where QColor(hex) was invalid.
inline std::optional<uint32_t> parseRgb(std::string_view s)
{
    const auto d = argbDigits(s);
    if (!d) return std::nullopt;
    return static_cast<uint32_t>(std::stoul(d->substr(2), nullptr, 16));
}

} // namespace lyra::color
