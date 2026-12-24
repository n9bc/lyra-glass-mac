// Lyra — #175 TX Waterfall callsign ID orchestrator.  See WaterfallIdController.h.

#include "WaterfallIdController.h"

#include "audio/TxAudioRoute.h"
#include "prefs.h"
#include "hl2_stream.h"
#include "wdsp_engine.h"
#include "bandplan.h"            // amateurBandContains — region-aware ham-band lockout

#include <QTimer>

using lyra::ui::Prefs;
using lyra::ipc::HL2Stream;
using lyra::dsp::WdspEngine;

WaterfallIdController::WaterfallIdController(Prefs *prefs, HL2Stream *stream,
                                            WdspEngine *engine, QObject *parent)
    : QObject(parent), prefs_(prefs), stream_(stream), engine_(engine) {
    cadence_ = new QTimer(this);
    cadence_->setSingleShot(false);
    connect(cadence_, &QTimer::timeout, this, &WaterfallIdController::onCadence);

    // Un-key timer: when the burst audio has played out, drop MOX.  If the
    // burst never actually keyed (e.g. external inhibit blocked it), restore
    // here directly so the flat state can't get stuck on.
    unkey_ = new QTimer(this);
    unkey_->setSingleShot(true);
    connect(unkey_, &QTimer::timeout, this, [this]() {
        if (!burstActive_) return;
        if (stream_->moxActive()) {
            stream_->requestMox(false);   // exitFlat() runs on the mox-false edge
        } else {
            burstActive_ = false;
            exitFlat();
        }
    });

    connect(prefs_, &Prefs::wfIdEnabledChanged,
            this, &WaterfallIdController::onArmedChanged);
    connect(prefs_, &Prefs::wfIdIntervalMinChanged,
            this, &WaterfallIdController::onIntervalChanged);
    connect(stream_, &HL2Stream::moxActiveChanged,
            this, &WaterfallIdController::onMoxChanged);
}

bool WaterfallIdController::ssbOk() const {
    const QString m = engine_->mode().toUpper();
    return m == QLatin1String("USB") || m == QLatin1String("LSB");
}

int WaterfallIdController::wdspTxModeFor(const QString &uiMode) const {
    const QString m = uiMode.toUpper();   // mirror of main.cpp's wdspTxModeFor
    if (m == QLatin1String("LSB"))  return 0;
    if (m == QLatin1String("USB"))  return 1;
    if (m == QLatin1String("DSB"))  return 2;
    if (m == QLatin1String("CWL"))  return 3;
    if (m == QLatin1String("CWU"))  return 4;
    if (m == QLatin1String("FM"))   return 5;
    if (m == QLatin1String("AM"))   return 6;
    if (m == QLatin1String("DIGU")) return 7;
    if (m == QLatin1String("DIGL")) return 9;
    if (m == QLatin1String("SAM"))  return 10;
    return 1;                              // USB default
}

void WaterfallIdController::onArmedChanged() {
    if (prefs_->wfIdEnabled()) {
        fireOnce();                         // send once immediately on arm
        const int mins = prefs_->wfIdIntervalMin();
        if (mins > 0) cadence_->start(mins * 60 * 1000);   // then repeat
        else          cadence_->stop();                    // 0 = once only
    } else {
        cadence_->stop();                   // a live burst still finishes + restores
    }
}

void WaterfallIdController::onIntervalChanged() {
    if (!prefs_->wfIdEnabled()) return;
    const int mins = prefs_->wfIdIntervalMin();
    if (mins > 0) cadence_->start(mins * 60 * 1000);
    else          cadence_->stop();
}

void WaterfallIdController::onCadence() {
    fireOnce();
}

void WaterfallIdController::onMoxChanged(bool on) {
    // Restore once OUR burst's key fully drops (wire MOX clears after the keyup
    // sequence).  Guarded by burstActive_ so a normal operator transmission is
    // never touched.  Fires for ANY drop (normal / safety-timeout / inhibit).
    if (!on && burstActive_) {
        burstActive_ = false;
        unkey_->stop();
        exitFlat();
    }
}

void WaterfallIdController::fireOnce() {
    if (burstActive_) return;               // one burst at a time
    if (!prefs_->wfIdEnabled()) return;
    if (!ssbOk()) return;                   // USB/LSB voice only (digital carries the call already)
    // HAM BANDS ONLY (operator-locked, legal/public-airwaves): a waterfall
    // callsign image is a Part-97 courtesy — illegal anywhere outside an
    // amateur allocation (11m/CB, a SW-broadcast slot at 7.310, etc.).  The
    // check is region-aware (Settings → Hardware band plan).  Hard guard on
    // the live RX1 freq so NO tune source (panadapter/TCI spot/keypad/memory/
    // band) can ever fire an ID out of band, even if the chip is armed.
    const auto rxHz = static_cast<qint64>(stream_->rx1FreqHz());
    if (stream_->xvtrMatchingSlot(rxHz) < 0
        && !lyra::ui::amateurBandContains(prefs_->bandPlanRegion(),
                                          prefs_->bandPlanCountry(),
                                          static_cast<double>(rxHz)))
        return;
    if (stream_->moxActive()) return;       // defer while the operator is keyed
    const QString call = prefs_->callsign().trimmed();
    if (call.isEmpty()) return;
    // The key-down gate before the flat switch, so a refused burst changes nothing.
    if (!stream_->keyDownAllowed(lyra::engine::txrules::Source::WaterfallId)) return;

    enterFlat();
    // LSB pre-mirrors the raster (enterFlat forced DIGL, which flips audio↔RF).
    const bool lsb = engine_->mode().toUpper() == QLatin1String("LSB");
    const int ms = stream_->pushWaterfallIdAudio(call, prefs_->wfIdLevel(), lsb);
    if (ms <= 0) { exitFlat(); return; }    // nothing rendered → undo the flat switch
    burstActive_ = true;
    stream_->requestMox(true, lyra::ipc::HL2Stream::PttSource::Manual,
                        lyra::engine::txrules::Source::WaterfallId);   // key — the TX pump paints the bridge burst
    unkey_->start(ms + 250);                // burst length + a short keyup tail
}

void WaterfallIdController::enterFlat() {
    // Transient, NON-persisted reproduction of the validated DIGU flat state.
    // Touches only live wire/stream state — never Prefs/QSettings.
    // The burst alone is heard, whole native rack OFF (EQ / Comp / Plate / Speech).
    lyra::audio::holdTxForId(true, prefs_->micSource(), engine_->mode());
    const bool lsb = engine_->mode().toUpper() == QLatin1String("LSB");
    // DIGL : DIGU — flat WDSP TXA, matched sideband.  PHROT and the leveler are
    // off in these modes whatever their settings, which stay the operator's.
    stream_->setTxMode(lsb ? 9 : 7);
}

void WaterfallIdController::exitFlat() {
    // Put everything back from the operator's UNTOUCHED selections, or give TX
    // to a TCI app or browser voice session that holds it (audio/TxAudioRoute).
    const QString m = engine_->mode();
    stream_->setTxMode(wdspTxModeFor(m));
    lyra::audio::holdTxForId(false, prefs_->micSource(), m);
}
