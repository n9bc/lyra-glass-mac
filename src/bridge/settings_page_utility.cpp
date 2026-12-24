// Lyra — native Settings entries for the utility pages: Weather, Apps, Noise,
// Calibration.
// Each mirrors its SettingsDialog::build*Tab(): same stores, same side effects.

#include "bridge/settings_pages_internal.h"

#include "tunermemory.h"

#include "appsstore.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "rig/RigScope.h"
#include "time_stations.h"
#include "wdsp_engine.h"
#include "wxservice.h"

#include <QObject>
#include <QPointer>
#include <QSettings>
#include <QVariantList>
#include <QVariantMap>

#include <cmath>

namespace lyra::bridge::settings_pages {

namespace {

// ── Weather ────────────────────────────────────────────────────────────────

void registerWeather(Table &t)
{
    // Light the header badges and fire one toast.
    t.actions["wx.test"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.wx) return {};
        s.wx->fireTestSnapshot();
        return true;
    };
}

// ── Apps ───────────────────────────────────────────────────────────────────
// Eight named rows (AppShortcuts::kMax), always all of them, as the classic
// grid shows: an unused row is an empty one.

QVariantMap appToMap(const lyra::AppShortcut &e)
{
    return {{QStringLiteral("name"), e.name},
            {QStringLiteral("path"), e.path},
            {QStringLiteral("args"), e.args},
            {QStringLiteral("autoStart"), e.autoStart}};
}

lyra::AppShortcut appFromMap(const QVariantMap &m)
{
    lyra::AppShortcut e;
    e.name = m.value(QStringLiteral("name")).toString().trimmed();
    e.path = m.value(QStringLiteral("path")).toString().trimmed();
    e.args = m.value(QStringLiteral("args")).toString();
    e.autoStart = m.value(QStringLiteral("autoStart")).toBool();
    return e;
}

void registerApps(Table &t)
{
    t.entries["apps.list"] = {
        [](const Services &) -> QVariant {
            const auto saved = lyra::AppShortcuts::load();
            QVariantList rows;
            for (int i = 0; i < lyra::AppShortcuts::kMax; ++i)
                rows.append(appToMap(i < saved.size() ? saved[i] : lyra::AppShortcut{}));
            return rows;
        },
        [](const Services &, const QVariant &v) -> bool {
            if (v.typeId() != QMetaType::QVariantList) return false;
            QVector<lyra::AppShortcut> list;
            for (const QVariant &row : v.toList()) {
                if (list.size() == lyra::AppShortcuts::kMax) break;
                list.append(appFromMap(row.toMap()));
            }
            lyra::AppShortcuts::save(list);
            return true;
        }};

    // Start one row's program now (skipped if already running).  Returns the
    // status line the classic tab put on the main window's status bar.
    t.actions["apps.launch"] = [](const Services &, const QVariant &arg) -> QVariant {
        QString msg;
        lyra::AppShortcuts::launch(appFromMap(arg.toMap()), &msg);
        return msg;
    };
}

// ── Noise ──────────────────────────────────────────────────────────────────
// The captured NR-C profiles (.lnp files) the engine keeps.

void registerNoise(Table &t)
{
    // [{name, info}] — info is the engine's one-line summary (rate, FFT size).
    t.actions["noise.list"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.engine) return {};
        QVariantList out;
        for (const QString &n : s.engine->noiseProfiles())
            out.append(QVariantMap{{QStringLiteral("name"), n},
                                   {QStringLiteral("info"), s.engine->noiseProfileInfo(n)}});
        return out;
    };
    t.entries["noise.dir"] = {[](const Services &s) -> QVariant {
        return s.engine ? QVariant(s.engine->noiseProfilesDir()) : QVariant();
    }, nullptr};
    // {old, new} -> false when the new name is taken.
    t.actions["noise.rename"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        const QString from = m.value(QStringLiteral("old")).toString();
        const QString to = m.value(QStringLiteral("new")).toString().trimmed();
        if (!s.engine || from.isEmpty() || to.isEmpty()) return false;
        return s.engine->renameNoiseProfile(from, to);
    };
    // A list of names.  Removes the files: the page confirms first, as the
    // classic tab does.
    t.actions["noise.delete"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.engine) return false;
        for (const QVariant &n : arg.toList()) s.engine->deleteNoiseProfile(n.toString());
        return true;
    };
}

// ── Calibration ────────────────────────────────────────────────────────────
// The reference-oscillator trim (HL2Stream::freqCorrection) and its
// time-station measurement.  The measurement retunes RX1 (never transmits):
// picking a station saves the dial and mode, tunes USB 1 kHz below the
// carrier and starts measuring; stopping puts the dial and mode back.  The
// arithmetic is buildCalibrationTab's, unchanged.

QString calKey(const char *logical)
{
    return lyra::rig::scope::rigKey(QString::fromLatin1(logical));
}

double calStationMHz()
{
    return QSettings().value(calKey("cal/stationMHz"), 10.0).toDouble();
}

struct CalState {
    bool measuring = false;
    bool autoTuned = false;
    quint32 savedFreq = 0;
    QString savedMode;
    // Latest freqCalUpdated reading and what it suggests.
    bool haveReading = false;
    double measuredHz = 0, snrDb = 0;
    int windows = 0;
    bool strong = false, valid = false;
    double suggested = 1.0, errorHz = 0;
    // The tone the station should make at this dial (station - dial, in USB).
    double expectedHz = 0;
    QPointer<lyra::dsp::WdspEngine> watched;
    QMetaObject::Connection conn;
};

CalState &calState()
{
    static CalState st;
    return st;
}

void calOnReading(const Services &s, double measuredHz, double snrDb, int windows)
{
    CalState &st = calState();
    st.haveReading = true;
    st.measuredHz = measuredHz;
    st.snrDb = snrDb;
    st.windows = windows;
    st.valid = false;
    if (!s.stream) return;
    const double D = static_cast<double>(s.stream->rx1FreqHz());
    const double station = calStationMHz() * 1.0e6;
    const double expected = station - D;   // USB: carrier tone = RF - dial
    st.expectedHz = expected;
    st.strong = snrDb >= 10.0 && measuredHz > 50.0;
    const bool sane = expected > 100.0 && expected < 3000.0
                      && std::abs(measuredHz - expected) < 500.0;
    if (st.strong && sane && D > 1.0e6) {
        constexpr double kMeasureSign = +1.0;
        const double eHw = kMeasureSign * (station - D - measuredHz) / D;
        st.suggested = s.stream->freqCorrection() * (1.0 / (1.0 + eHw));
        st.errorHz = measuredHz - expected;
        st.valid = true;
    }
}

// Starts listening to the engine's readings once; the Services pointers are
// the dialog's and outlive it.
void calWatch(const Services &s)
{
    CalState &st = calState();
    if (!s.engine || st.watched == s.engine) return;
    QObject::disconnect(st.conn);
    st.watched = s.engine;
    st.conn = QObject::connect(s.engine, &lyra::dsp::WdspEngine::freqCalUpdated, s.engine,
                               [s](double hz, double snr, int win) { calOnReading(s, hz, snr, win); });
}

void calSetMeasuring(const Services &s, bool on)
{
    CalState &st = calState();
    if (!s.engine || !s.stream) return;
    calWatch(s);
    s.engine->setFreqCalMeasuring(on);
    st.measuring = on;
    if (on) {
        st.haveReading = false;
        st.valid = false;
    } else if (st.autoTuned && !s.stream->bandReplayRefuses()) {   // stop: put the dial and mode back
        s.stream->setRx1FreqHz(st.savedFreq);
        if (s.prefs && !st.savedMode.isEmpty()) s.prefs->setMode(st.savedMode);
        st.autoTuned = false;
    }
}

void registerCalibration(Table &t)
{
    t.entries["cal.correction"] = {
        [](const Services &s) -> QVariant {
            return s.stream ? QVariant(s.stream->freqCorrection()) : QVariant();
        },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const double f = v.toDouble(&ok);
            // The classic spin box's range (HL2Stream clamps to the same).
            if (!s.stream || !ok || f < 0.999 || f > 1.001) return false;
            s.stream->setFreqCorrection(f);
            return true;
        }};
    t.entries["cal.stationMHz"] = {
        [](const Services &) -> QVariant { return calStationMHz(); },
        [](const Services &, const QVariant &v) -> bool {
            bool ok = false;
            const double mhz = v.toDouble(&ok);
            if (!ok || mhz < 0.1 || mhz > 30.0) return false;
            QSettings().setValue(calKey("cal/stationMHz"), mhz);
            return true;
        }};
    t.entries["cal.measuring"] = {
        [](const Services &) -> QVariant { return calState().measuring; },
        [](const Services &s, const QVariant &v) -> bool {
            if (!s.engine || !s.stream) return false;
            calSetMeasuring(s, v.toBool());
            return true;
        }};
    // What the page shows under Measure; polled while measuring.
    t.entries["cal.status"] = {
        [](const Services &s) -> QVariant {
            calWatch(s);
            const CalState &st = calState();
            return QVariantMap{
                {QStringLiteral("available"), s.engine && s.stream},
                {QStringLiteral("measuring"), st.measuring},
                {QStringLiteral("haveReading"), st.haveReading},
                {QStringLiteral("measuredHz"), st.measuredHz},
                {QStringLiteral("snrDb"), st.snrDb},
                {QStringLiteral("windows"), st.windows},
                {QStringLiteral("strong"), st.strong},
                {QStringLiteral("valid"), st.valid},
                {QStringLiteral("suggested"), st.suggested},
                {QStringLiteral("errorHz"), st.errorHz},
                {QStringLiteral("expectedHz"), st.expectedHz}};
        },
        nullptr};

    t.actions["cal.reset"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return false;
        s.stream->setFreqCorrection(1.0);
        return true;
    };
    t.actions["cal.restorePrevious"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return false;
        s.stream->setFreqCorrection(
            QSettings().value(calKey("cal/freqCorrectionPrev"), 1.0).toDouble());
        return true;
    };
    // [{label, freqHz}] — the stations the operator's region can hear.
    t.actions["cal.stations"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return QVariantList();
        lyra::ui::TimeStations ts(s.prefs, s.stream);
        return ts.calStations(s.prefs ? s.prefs->bandPlanRegion() : QString());
    };
    // freqHz: tune USB 1 kHz below the carrier and start measuring.
    t.actions["cal.pickStation"] = [](const Services &s, const QVariant &arg) -> QVariant {
        bool ok = false;
        const double freqHz = arg.toDouble(&ok);
        if (!s.engine || !s.stream || !ok || freqHz < 1.0e5 || freqHz > 3.0e7) return false;
        if (s.stream->bandReplayRefuses()) return false;
        CalState &st = calState();
        if (!st.autoTuned) {   // snapshot once
            st.savedFreq = s.stream->rx1FreqHz();
            st.savedMode = s.prefs ? s.prefs->mode() : QString();
            st.autoTuned = true;
        }
        QSettings().setValue(calKey("cal/stationMHz"), freqHz / 1.0e6);
        s.stream->setRx1FreqHz(static_cast<quint32>(freqHz - 1000.0));
        if (s.prefs) s.prefs->setMode(QStringLiteral("USB"));
        calSetMeasuring(s, true);
        return true;
    };
    t.actions["cal.applySuggested"] = [](const Services &s, const QVariant &) -> QVariant {
        const CalState &st = calState();
        if (!s.stream || !st.valid) return false;
        s.stream->setFreqCorrection(st.suggested);
        return true;
    };
}

} // namespace

// Tuner: the manual-ATU memory editor (SettingsDialog::buildTunerTab).  The
// antenna, names, points and match window are Q_PROPERTYs ("tuner:<prop>");
// these are the editor's buttons.
static void registerTuner(Table &t)
{
    using lyra::ui::TunerMemory;
    // {index, name}
    t.actions["tuner.rename"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        const int i = m.value(QStringLiteral("index"), -1).toInt();
        if (!s.tuner || i < 0 || i >= s.tuner->antennaNames().size()) return false;
        s.tuner->renameAntenna(i, m.value(QStringLiteral("name")).toString());
        return true;
    };
    // {index, freqHz, input, output, inductor, note}; a bad frequency is refused.
    t.actions["tuner.edit"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        const int i = m.value(QStringLiteral("index"), -1).toInt();
        const double hz = m.value(QStringLiteral("freqHz")).toDouble();
        if (!s.tuner || i < 0 || i >= s.tuner->pointCount() || hz <= 0) return false;
        s.tuner->editPoint(i, hz, m.value(QStringLiteral("input")).toString(),
                           m.value(QStringLiteral("output")).toString(),
                           m.value(QStringLiteral("inductor")).toString(),
                           m.value(QStringLiteral("note")).toString());
        return true;
    };
    // Stores the dial frequency (14.100 MHz when there is no dial yet).
    t.actions["tuner.addCurrent"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.tuner) return false;
        double f = s.tuner->currentFreqHz();
        if (f <= 0) f = 14'100'000.0;
        s.tuner->storePoint(f, QString(), QString(), QString(), QString());
        return true;
    };
    t.actions["tuner.delete"] = [](const Services &s, const QVariant &arg) -> QVariant {
        bool ok = false;
        const int i = arg.toInt(&ok);
        if (!s.tuner || !ok || i < 0 || i >= s.tuner->pointCount()) return false;
        s.tuner->deletePoint(i);
        return true;
    };
    // The page confirms first.
    t.actions["tuner.clear"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.tuner) return false;
        s.tuner->clearActiveAntenna();
        return true;
    };
}

void registerUtilityPages(Table &t)
{
    registerWeather(t);
    registerApps(t);
    registerNoise(t);
    registerCalibration(t);
    registerTuner(t);
}

} // namespace lyra::bridge::settings_pages
