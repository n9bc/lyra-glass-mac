// Lyra — native Settings entries for the PA Gain page (SettingsDialog::
// buildPaGainTab): per-band PA gain and full output, the watts Max cap and its
// arm gate, and the per-band PWR meter calibration.  Same HL2Stream setters as
// the classic tab; each persists and re-applies live on the TX band.
//
// Nothing here keys the radio.  Calibration reads a carrier the operator keys
// with TUN (live, or the sample latched while the band was tuned).

#include "bridge/settings_pages_internal.h"

#include "bands.h"
#include "hl2_stream.h"
#include "prefs.h"

#include <QVariantList>
#include <QVariantMap>

#include <algorithm>
#include <cmath>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::ipc::HL2Stream;

bool validBand(int i) { return i >= 0 && i < lyra::kPaPowerBandCount; }

QString bandName(int i)
{
    return validBand(i) ? QString::fromUtf8(lyra::paPowerBandName(i)) : QString();
}

int rxBand(const HL2Stream &s) { return lyra::paPowerBandIndexForFreq(static_cast<int>(s.rx1FreqHz())); }
int txBand(const HL2Stream &s) { return lyra::paPowerBandIndexForFreq(static_cast<int>(s.txFreqHz())); }
bool keyed(const HL2Stream &s) { return s.moxActive() || s.cwKeyingActive(); }

bool anyFullOutput(const HL2Stream &s)
{
    for (int i = 0; i < lyra::kPaPowerBandCount; ++i)
        if (s.fullOutputForBand(i) > 0.0) return true;
    return false;
}

// A {band, value} argument; false when the band is out of range or the value
// isn't a number.
bool bandValue(const QVariant &arg, int *band, double *value)
{
    const QVariantMap m = arg.toMap();
    bool okB = false, okV = false;
    *band = m.value(QStringLiteral("band")).toInt(&okB);
    *value = m.value(QStringLiteral("value")).toDouble(&okV);
    return okB && okV && validBand(*band) && std::isfinite(*value);
}

void registerPaGain(Table &t)
{
    // The watts Max cap; 0 = off.  Setting 0 also disarms it (HL2Stream).
    t.entries["pa.maxOutputW"] = {
        [](const Services &s) -> QVariant { return s.stream ? QVariant(s.stream->maxOutputW()) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const double w = v.toDouble(&ok);
            if (!s.stream || !ok || !std::isfinite(w) || w < 0.0 || w > 200.0) return false;
            s.stream->setMaxOutputW(w);
            return true;
        }};
    // The cap's arm gate.  Arming needs a cap value (HL2Stream refuses without
    // one) and at least one band's Full Output, so an uncalibrated cap can't
    // silently hold every band at the conservative ~30 % fallback.  The classic
    // tab enforces the second rule in its UI; here it's enforced for every
    // caller.  An already-armed cap can always be disarmed.
    t.entries["pa.capArmed"] = {
        [](const Services &s) -> QVariant { return s.stream ? QVariant(s.stream->capArmed()) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            if (!s.stream || !v.canConvert<bool>()) return false;
            const bool on = v.toBool();
            if (on && !s.stream->capArmed() && !anyFullOutput(*s.stream)) return false;
            s.stream->setCapArmed(on);
            return s.stream->capArmed() == on;
        }};

    // One row per band, in the band grid's order.
    t.actions["pa.bands"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return {};
        QVariantList out;
        for (int i : lyra::paPowerBandDisplayOrder()) {
            out.append(QVariantMap{
                {QStringLiteral("band"), i},
                {QStringLiteral("name"), bandName(i)},
                {QStringLiteral("midMHz"), lyra::paPowerBandMidHz(i) / 1e6},
                {QStringLiteral("gain"), s.stream->paGainForBand(i)},
                {QStringLiteral("fullW"), s.stream->fullOutputForBand(i)},
                {QStringLiteral("trim"), s.stream->pwrTrimForBand(i)},
                {QStringLiteral("tuned"), s.stream->capTunedForBand(i)},
            });
        }
        return out;
    };
    t.actions["pa.setGain"] = [](const Services &s, const QVariant &arg) -> QVariant {
        int b = -1;
        double v = 0;
        if (!s.stream || !bandValue(arg, &b, &v)) return {};
        s.stream->setPaGainForBand(b, std::clamp(v, 0.0, 200.0));
        return true;
    };
    t.actions["pa.setFullOutput"] = [](const Services &s, const QVariant &arg) -> QVariant {
        int b = -1;
        double v = 0;
        if (!s.stream || !bandValue(arg, &b, &v)) return {};
        s.stream->setFullOutputForBand(b, std::clamp(v, 0.0, 200.0));
        return true;
    };
    // A row's Clear: PA gain back to neutral, Full Output unmeasured, and the
    // TUN-learned cap ceiling forgotten so the band re-learns cleanly.
    t.actions["pa.clearBand"] = [](const Services &s, const QVariant &arg) -> QVariant {
        bool ok = false;
        const int b = arg.toInt(&ok);
        if (!s.stream || !ok || !validBand(b)) return {};
        s.stream->setPaGainForBand(b, 100.0);
        s.stream->setFullOutputForBand(b, 0.0);
        s.stream->clearCapLearnForBand(b);
        return true;
    };
    t.actions["pa.clearTrim"] = [](const Services &s, const QVariant &arg) -> QVariant {
        bool ok = false;
        const int b = arg.toInt(&ok);
        if (!s.stream || !ok || !validBand(b)) return {};
        s.stream->setPwrTrimForBand(b, 1.0);
        return true;
    };

    // What the calibration card shows, polled while the page is open: the
    // setup traps (Split, CW, less than full tune drive) and the reading.
    t.actions["pa.calStatus"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return {};
        const HL2Stream &st = *s.stream;
        // The drive TUN keys at, by Settings → TX's tune-drive mode.
        const int mode = s.prefs ? s.prefs->tuneDriveMode() : 0;
        int pct = (st.txDriveLevel() * 100 + 127) / 255;
        QString source = QStringLiteral("TX Drive");
        if (mode == 1) {
            pct = s.prefs ? s.prefs->tuneDrivePct() : 100;
            source = QStringLiteral("Tune drive");
        } else if (mode == 2) {
            pct = s.prefs ? s.prefs->fixedTuneDrivePct() : 100;
            source = QStringLiteral("Fixed tune drive");
        }
        const int rx = rxBand(st);
        const double live = st.fwdPowerW();
        return QVariantMap{
            {QStringLiteral("split"), st.splitEnabled()},
            {QStringLiteral("inCw"), st.txModeIsCw()},
            {QStringLiteral("drivePct"), pct},
            {QStringLiteral("driveSource"), source},
            {QStringLiteral("rxBand"), bandName(rx)},
            {QStringLiteral("txBand"), bandName(txBand(st))},
            {QStringLiteral("keyed"), keyed(st)},
            {QStringLiteral("liveW"), std::isfinite(live) ? live : 0.0},
            {QStringLiteral("fullDrive"), st.driveInUseRaw() >= 255},
            {QStringLiteral("capturedW"), validBand(rx) ? st.capturedRawWForBand(rx) : 0.0},
            {QStringLiteral("capturedFullDrive"), validBand(rx) && st.capturedDriveForBand(rx) >= 255},
            {QStringLiteral("capArmed"), st.capArmed()},
        };
    };

    // "Calibrate this band": trim = your meter ÷ Lyra's raw reading, on the RX
    // band, from the live carrier if keyed, else the sample latched while it
    // was tuned.  At full drive the same reading is the band's Full Output.
    // Refuses (and says why) in the cases the classic tab refuses.
    t.actions["pa.calibrate"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.stream) return {};
        HL2Stream &st = *s.stream;
        auto result = [](const char *code, QVariantMap extra = {}) {
            extra.insert(QStringLiteral("result"), QString::fromLatin1(code));
            return QVariant(extra);
        };
        bool ok = false;
        const double entered = arg.toDouble(&ok);
        if (!ok || !std::isfinite(entered) || entered < 0.1 || entered > 200.0) return result("badValue");
        const int b = rxBand(st);
        if (!validBand(b)) return result("noBand");
        if (st.splitEnabled())
            return result("split", {{QStringLiteral("band"), bandName(b)},
                                    {QStringLiteral("txBand"), bandName(txBand(st))}});
        if (st.txModeIsCw()) return result("cw");
        if (st.capArmed()) return result("capArmed");
        const bool live = keyed(st);
        const double raw = live ? st.fwdPowerW() : st.capturedRawWForBand(b);
        if (std::isnan(raw) || raw < 0.25) return result("noReading");
        st.setPwrTrimForBand(b, entered / raw);
        const int drive = live ? st.driveInUseRaw() : st.capturedDriveForBand(b);
        const bool full = drive >= 255;
        if (full) st.setFullOutputForBand(b, entered);
        return result("ok", {{QStringLiteral("band"), bandName(b)},
                             {QStringLiteral("watts"), entered},
                             {QStringLiteral("fullOutputSet"), full}});
    };
}

} // namespace

void registerPaGainPage(Table &t)
{
    registerPaGain(t);
}

} // namespace lyra::bridge::settings_pages
