// Where a spot's comment says the station listens ("UP 2", "QSX 14205").
#pragma once

#include "bands.h"

#include <QRegularExpression>
#include <QString>
#include <QStringList>

#include <cmath>
#include <optional>

namespace lyra::ui {

// The carrier to transmit on, or nothing when the comment names no split, is
// unclear, or points outside the spot's own amateur band.  A bare "UP" is
// 1 kHz on CW and 5 kHz on phone (Brent, 2026-12-22); a range uses its lower end.
inline std::optional<qint64> spotSplitCarrier(const QString &comment, qint64 spotHz, const QString &mode) {
    static const QString num = QStringLiteral("(\\d+(?:[.,]\\d+)?)");
    static const QString unit = QStringLiteral("(?:\\s*(?:KHZ|K|MHZ))?(?![A-Z0-9]|[.,]\\d)");
    static const QString range = QStringLiteral("(?:\\s*(?:-|/|~|TO)\\s*") + num + QStringLiteral(")?");
    // The feeders add who spotted it.
    static const QRegularExpression spotter(QStringLiteral("(?:^|\\s)DE\\s+\\S+\\s*$"));
    static const QRegularExpression qsx(QStringLiteral("(?<![A-Z0-9])QSX\\s*[:=]?\\s*([+-]?)\\s*") + num + unit);
    static const QRegularExpression after(QStringLiteral("(?<![A-Z0-9])(UP|DOWN|DN)\\s*[:=+]?\\s*") + num + range + unit);
    static const QRegularExpression before(QStringLiteral("(?<![A-Z0-9.,-])") + num + range
                                           + QStringLiteral("\\s*(?:KHZ|K)?\\s*(UP|DOWN|DN)(?![A-Z0-9])"));
    static const QRegularExpression bare(QStringLiteral("(?:([A-Z]+)\\s+)?(?<![A-Z0-9])UP(?![A-Z0-9])(?:\\s+([A-Z]+))?"));

    QString t = comment.toUpper();
    t.remove(spotter);
    const int band = lyra::bandIndexForFreq(int(spotHz));
    const auto checked = [&](double hz) -> std::optional<qint64> {
        const qint64 v = std::llround(hz);
        if (band < 0 || v == spotHz || v <= 0 || v > 2147483647 || lyra::bandIndexForFreq(int(v)) != band) return std::nullopt;
        return v;
    };
    const auto value = [](const QString &s) { return QString(s).replace(QLatin1Char(','), QLatin1Char('.')).toDouble(); };
    // "14205", "14205.5" or "14.205".
    const auto absolute = [&](const QString &s) -> std::optional<qint64> {
        if (const auto khz = checked(value(s) * 1e3)) return khz;
        return checked(value(s) * 1e6);
    };
    constexpr double kMostKhz = 30;   // "599 UP" is a report, not 599 up
    const auto isOffset = [&](const QString &s) {
        const int dot = int(s.indexOf(QRegularExpression(QStringLiteral("[.,]"))));
        return value(s) <= kMostKhz && (dot < 0 || s.size() - dot <= 3);   // three decimals are a frequency
    };
    const auto offset = [&](const QString &word, const QString &a, const QString &b) {
        const double khz = b.isEmpty() ? value(a) : std::min(value(a), value(b));
        return checked(double(spotHz) + (word == QLatin1String("UP") ? khz : -khz) * 1e3);
    };

    if (const auto m = qsx.match(t); m.hasMatch()) {
        if (m.captured(1).isEmpty()) return absolute(m.captured(2));
        if (!isOffset(m.captured(2))) return std::nullopt;
        return checked(double(spotHz) + (m.captured(1) == QLatin1String("-") ? -1e3 : 1e3) * value(m.captured(2)));
    }
    if (const auto m = after.match(t); m.hasMatch())
        return isOffset(m.captured(2)) ? offset(m.captured(1), m.captured(2), m.captured(3)) : absolute(m.captured(2));
    if (const auto m = before.match(t); m.hasMatch() && isOffset(m.captured(1)))
        return offset(m.captured(3), m.captured(1), m.captured(2));
    if (const auto m = bare.match(t); m.hasMatch()) {
        static const QStringList notBefore{"BACK", "COME", "COMING", "HEADS", "PICKED", "SET", "SIGNED"};
        static const QStringList notAfter{"HERE", "THERE", "TO", "AGAIN"};
        if (notBefore.contains(m.captured(1)) || notAfter.contains(m.captured(2))) return std::nullopt;
        if (mode.startsWith(QLatin1String("CW"))) return checked(double(spotHz) + 1e3);
        static const QStringList phone{"USB", "LSB", "AM", "SAM", "DSB", "FM"};
        if (phone.contains(mode)) return checked(double(spotHz) + 5e3);
    }
    return std::nullopt;
}

}  // namespace lyra::ui
