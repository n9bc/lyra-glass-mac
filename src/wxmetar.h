// Lyra — wind from a weather.gov station observation
// (api.weather.gov/stations/<ICAO>/observations/latest), in mph.  Used by
// WxService::parseMetar; apart from it so it can be tested without a network.

#pragma once

#include <QByteArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QString>

namespace lyra::wx {

struct MetarWind {
    double sustainedMph = -1.0;   // <0 = no reading
    double gustMph      = -1.0;   // <0 = no reading (null when there is no gust)
    int    dirDeg       = -1;     // <0 = unknown
};

// Each value names its own unit, e.g. "wmoUnit:km_h-1".  A missing or unknown
// unit is read as km/h, the unit the service sends today: the wind still
// counts, and km/h is the slowest of these units, so a wrong guess can read
// low but can't raise a false alarm.
inline double nwsWindToMph(double value, const QString &unitCode) {
    const QString unit = unitCode.section(QLatin1Char(':'), -1);
    if (unit == QLatin1String("m_s-1")) return value * 2.23694;
    if (unit == QLatin1String("kt") || unit == QLatin1String("kn")) return value * 1.15078;
    if (unit == QLatin1String("mph") || unit == QLatin1String("mi_h-1")) return value;
    return value * 0.621371;      // km_h-1
}

inline MetarWind parseMetarWind(const QByteArray &body) {
    MetarWind w;
    const QJsonObject props = QJsonDocument::fromJson(body).object()
                                  .value(QStringLiteral("properties")).toObject();
    auto speed = [&props](const char *k) -> double {
        const QJsonObject q = props.value(QLatin1String(k)).toObject();
        const QJsonValue v = q.value(QStringLiteral("value"));
        return v.isDouble()       // null/absent -> -1
            ? nwsWindToMph(v.toDouble(), q.value(QStringLiteral("unitCode")).toString())
            : -1.0;
    };
    w.sustainedMph = speed("windSpeed");
    w.gustMph      = speed("windGust");
    const QJsonValue dir = props.value(QStringLiteral("windDirection")).toObject()
                               .value(QStringLiteral("value"));
    if (dir.isDouble() && dir.toDouble() >= 0) w.dirDeg = static_cast<int>(dir.toDouble());
    return w;
}

} // namespace lyra::wx
