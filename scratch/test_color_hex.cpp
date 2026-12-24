// Unit test for src/color_hex.h, the Qt-free colour helpers that replace
// QColor in the spot store.  Expected strings were produced by QColor itself
// (QColor::fromHsv(h,150,230).name(), QColor::fromRgba(..).name(HexArgb),
// QColor(QString).name(HexArgb)), so a pass means the spot colours are
// unchanged by dropping Qt Gui.
//   ctest --test-dir build -R color_hex

#include "color_hex.h"

#include <cstdio>
#include <string>

static int g_fail = 0;

static void expectEq(const std::string &got, const char *want, const char *what)
{
    if (got != want) {
        std::fprintf(stderr, "FAIL %s: got %s want %s\n", what, got.c_str(), want);
        ++g_fail;
    }
}

int main()
{
    using namespace lyra::color;

    struct { int h; const char *hex; } hsv[] = {
        {0, "#e65f5f"},   {1, "#e6615f"},   {59, "#e6e45f"},  {60, "#e6e65f"},
        {119, "#61e65f"}, {120, "#5fe65f"}, {179, "#5fe6e4"}, {180, "#5fe6e6"},
        {239, "#5f61e6"}, {240, "#5f5fe6"}, {299, "#e45fe6"}, {300, "#e65fe6"},
        {359, "#e65f61"},
    };
    for (const auto &c : hsv)
        expectEq(hsvToHex(c.h, 150, 230), c.hex, "hsvToHex");

    expectEq(argbToHex(0xFFFFD700u), "#ffffd700", "argbToHex gold");
    expectEq(argbToHex(0x80123456u), "#80123456", "argbToHex alpha");

    expectEq(normalizeToArgbHex("#00e5ff"), "#ff00e5ff", "parse #rrggbb");
    expectEq(normalizeToArgbHex("#ABC"), "#ffaabbcc", "parse #rgb");
    expectEq(normalizeToArgbHex("#80123456"), "#80123456", "parse #aarrggbb");
    expectEq(normalizeToArgbHex("bogus"), "#ff000000", "parse invalid");
    expectEq(normalizeToArgbHex(""), "#ff000000", "parse empty");

    // parseRgb: what the console bridge did with QColor(hex).rgb() & 0xFFFFFF,
    // nullopt where QColor was invalid.
    struct { const char *in; long want; } rgb[] = {
        {"#00e5ff", 0x00e5ff}, {"#ABC", 0xaabbcc}, {"#80123456", 0x123456},
        {"#000000", 0x000000}, {"bogus", -1}, {"", -1}, {"#12345", -1},
        {"#gggggg", -1},
    };
    for (const auto &c : rgb) {
        const auto got = parseRgb(c.in);
        const long g = got ? static_cast<long>(*got) : -1;
        if (g != c.want) {
            std::fprintf(stderr, "FAIL parseRgb(%s): got %lx want %lx\n", c.in, g, c.want);
            ++g_fail;
        }
    }

    if (g_fail == 0) std::puts("color_hex: all passed");
    return g_fail == 0 ? 0 : 1;
}
