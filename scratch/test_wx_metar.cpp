// Wind from a weather.gov station observation (src/wxmetar.h): each value is
// converted by the unit it names.  Made-up replies in the live feed's shape.
// No network, no running service.
//
// Build + run:  cmake --build build --target test_wx_metar
//               ./build/test_wx_metar    (or ctest -R '^wx_metar$')

#include "wxmetar.h"
#include "wxservice.h"

#include <cmath>
#include <cstdio>

using namespace lyra::wx;

static int g_fail = 0;
#define CHECK(cond)                                                            \
    do {                                                                       \
        if (!(cond)) {                                                         \
            std::fprintf(stderr, "FAIL %s:%d  %s\n", __FILE__, __LINE__,       \
                         #cond);                                               \
            ++g_fail;                                                          \
        }                                                                      \
    } while (0)

static const char *kKmh = R"("wmoUnit:km_h-1")";
static const char *kMs  = R"("wmoUnit:m_s-1")";

// `unit` and the values are raw JSON, so null can be given.
static MetarWind wind(const char *unit, const char *speed, const char *gust)
{
    const QByteArray u(unit);
    return parseMetarWind(
        R"-({"properties": {"windDirection": {"unitCode": "wmoUnit:degree_(angle)", "value": 210, "qualityControl": "V"},)-"
        R"( "windSpeed": {"unitCode": )" + u + R"(, "value": )" + speed + R"(, "qualityControl": "V"},)"
        R"( "windGust": {"unitCode": )" + u + R"(, "value": )" + gust + R"(, "qualityControl": "Z"}}})");
}
static bool about(double a, double b) { return std::abs(a - b) < 0.05; }

int main()
{
    // KJFK as the service sent it: 12 knots, no gust.
    MetarWind w = wind(kKmh, "22.212", "null");
    CHECK(about(w.sustainedMph, 13.8));
    CHECK(w.gustMph < 0);
    CHECK(w.dirDeg == 210);

    // The other units, and the older "unit:" prefix.
    CHECK(about(wind(kMs, "10", "15").sustainedMph, 22.4));
    CHECK(about(wind(kMs, "10", "15").gustMph, 33.55));
    CHECK(about(wind(R"("unit:m_s-1")", "10", "null").sustainedMph, 22.4));
    CHECK(about(wind(R"("wmoUnit:kt")", "20", "null").sustainedMph, 23.0));
    CHECK(about(wind(R"("wmoUnit:kn")", "20", "null").sustainedMph, 23.0));
    CHECK(about(wind(R"("wmoUnit:mi_h-1")", "20", "null").sustainedMph, 20.0));

    // A gust counts without a speed; two nulls, or no usable reply, give no wind.
    w = wind(kKmh, "null", "50");
    CHECK(w.sustainedMph < 0);
    CHECK(about(w.gustMph, 31.1));
    w = wind(kKmh, "null", "null");
    CHECK(w.sustainedMph < 0 && w.gustMph < 0);
    w = parseMetarWind("not json");
    CHECK(w.sustainedMph < 0 && w.gustMph < 0 && w.dirDeg < 0);
    CHECK(about(wind(kKmh, "0", "null").sustainedMph, 0.0));   // calm is a reading

    // An unknown or missing unit is read as km/h.
    CHECK(about(wind(R"("wmoUnit:furlong")", "22.212", "null").sustainedMph, 13.8));
    CHECK(about(wind("null", "22.212", "null").sustainedMph, 13.8));

    // Against the default gust limit (40 mph): 40 km/h is 25 mph, 70 km/h is 43.
    const double limit = WxConfig().windGustMph;
    CHECK(limit == 40.0);
    CHECK(wind(kKmh, "30", "40").gustMph < limit);
    CHECK(wind(kKmh, "30", "70").gustMph > limit);

    std::printf(g_fail ? "%d FAILED\n" : "wx_metar: all passed\n", g_fail);
    return g_fail ? 1 : 0;
}
