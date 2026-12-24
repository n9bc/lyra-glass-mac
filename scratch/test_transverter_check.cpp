// What "xvtr.set" refuses to save (src/bridge/transverter_check.h), and that
// settings_page_glass.cpp still asks it, since that file needs the whole
// engine and cannot be linked here.
//
// Build + run:  cmake --build build --target test_transverter_check
//               ./build/test_transverter_check    (or ctest -R '^transverter_check$')

#include "bridge/transverter_check.h"

#include <cstdio>
#include <fstream>
#include <limits>
#include <sstream>

using namespace lyra::bridge::transverter;

static int g_fail = 0;
#define CHECK(cond)                                                            \
    do {                                                                       \
        if (!(cond)) {                                                         \
            std::fprintf(stderr, "FAIL %s:%d  %s\n", __FILE__, __LINE__,       \
                         #cond);                                               \
            ++g_fail;                                                          \
        }                                                                      \
    } while (0)

// A 2 m transverter with a 28 MHz radio side.
static Slot two() { return {3, true, true, "2 m", 144e6, 148e6, 116e6, 0}; }

template <class Change>
static std::string with(Change change, const std::vector<Slot> &others = {})
{
    Slot s = two();
    change(s);
    return problem(s, int(s.name.size()), others);
}
static bool has(const std::string &text, const char *part) { return text.find(part) != std::string::npos; }

int main()
{
    CHECK(with([](Slot &) {}).empty());
    CHECK(with([](Slot &) {}, {two()}).empty());   // it does not overlap itself
    CHECK(has(with([](Slot &s) { s.name = ""; }), "name"));
    CHECK(has(with([](Slot &s) { s.name = "a very long name"; }), "12 characters"));
    CHECK(has(with([](Slot &s) { s.high = s.low; }), "end above"));
    CHECK(has(with([](Slot &s) { s.lo = std::numeric_limits<double>::quiet_NaN(); }), "can't be used"));

    // The radio's own range, the dial's, and what the transverter can reach.
    CHECK(has(with([](Slot &s) { s.low = 14e6; s.high = 14.35e6; s.lo = 0; }), "by itself"));
    CHECK(has(with([](Slot &s) { s.high = 5e9; }), "dial stops"));
    CHECK(has(with([](Slot &s) { s.lo = 144e6; }), "below the band"));
    CHECK(has(with([](Slot &s) { s.lo = -1; }), "below the band"));
    CHECK(has(with([](Slot &s) { s.lo = 100e6; }), "stops at 38.4"));
    CHECK(has(with([](Slot &s) { s.error = -2e6; }), "1 MHz at most"));
    CHECK(with([](Slot &s) { s.high = 146.4e6; s.lo = 108e6; }).empty());
    CHECK(has(with([](Slot &s) { s.high = 146.4e6; s.lo = 108e6; s.error = -10; }), "stops at 38.4"));

    // Two slots that are on can't claim one frequency; both ends are in the band.
    Slot other{0, true, true, "VHF", 148e6, 149e6, 116e6, 0};
    CHECK(has(with([](Slot &) {}, {other}), "overlaps slot 1, VHF"));
    other.setUp = false;
    CHECK(has(with([](Slot &) {}, {other}), "example"));
    other.low = 148e6 + 1;
    CHECK(with([](Slot &) {}, {other}).empty());
    other.low = 144e6;
    other.enabled = false;
    CHECK(with([](Slot &) {}, {other}).empty());

    // Off, half a set of figures can be put by.
    CHECK(with([](Slot &s) { s.enabled = false; s.low = 0; }).empty());

    std::ifstream f(LYRA_SOURCE_DIR "/src/bridge/settings_page_glass.cpp");
    std::stringstream text;
    text << f.rdbuf();
    const std::string src = text.str();
    const auto ask = src.find("transverter::problem("), save = src.find("xv->setSlot(");
    CHECK(ask != std::string::npos && save != std::string::npos && ask < save);

    if (g_fail) {
        std::fprintf(stderr, "%d check(s) failed\n", g_fail);
        return 1;
    }
    std::printf("test_transverter_check: all pass\n");
    return 0;
}
