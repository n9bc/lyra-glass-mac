// Lyra — engine host wiring: mode, PureSignal UI mode, digital TX drive,
// CTUNE span / filter edges and the TX and RX bandpass.  Moved from main.cpp
// unchanged (ticket 07); see engine/EngineHostWiring.h.

#include "engine/EngineHostWiring.h"
#include "engine/EngineHost.h"

#include "audio/TxAudioRoute.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "statusbus.h"
#include "wdsp_engine.h"

#include <QObject>
#include <QString>

namespace lyra::engine::wiring {

void txModeFollow(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *wdspEngine,
                  lyra::ui::Prefs *prefs, lyra::engine::EngineHost *host)
{
        // USB-stuck-LSB fix (origin/main TX-1 8a-tx-mode): TX
        // tracks the operator's RX sideband.  Push the current
        // mode now (channel sits at create-time 0=LSB otherwise)
        // + on every RX-mode change.
        auto wdspTxModeFor = [](const QString &uiMode) -> int {
            const QString m = uiMode.toUpper();
            // WDSP TXA modulation mode (coincides with the RX modeToWdsp
            // enum for these).  AM/DSB/FM now pass through (were all
            // clamped to USB) so WDSP's TXA modulates them natively as
            // symmetric double-sideband instead of a one-sided USB signal.
            // SAM is an RX-only demod — WDSP TXA has no sync-AM modulator,
            // so keying in SAM transmits AM (Thetis parity).
            if (m == QStringLiteral("LSB"))  return 0;
            if (m == QStringLiteral("USB"))  return 1;
            if (m == QStringLiteral("DSB"))  return 2;
            if (m == QStringLiteral("CWL"))  return 3;
            if (m == QStringLiteral("CWU"))  return 4;
            if (m == QStringLiteral("FM"))   return 5;
            if (m == QStringLiteral("AM"))   return 6;
            if (m == QStringLiteral("SAM"))  return 6;   // TX SAM -> AM
            if (m == QStringLiteral("DIGU")) return 7;
            if (m == QStringLiteral("DIGL")) return 9;
            if (m == QStringLiteral("DRM"))  return 11;
            return 1;       // USB default
        };
        // #50 native-rack gate: the mode, not the source, decides whether the
        // WHOLE mic DSP rack steps aside (audio/TxAudioRoute has the modes and
        // why) — a voice op in USB still gets the EQ.
        QObject::connect(wdspEngine,
                         &lyra::dsp::WdspEngine::modeChanged,
                         stream, [stream, wdspEngine, wdspTxModeFor]() {
            if (stream->bandReplayOn()) return;   // an old band's mode is not for TX
            const QString m = wdspEngine->mode();
            stream->setTxMode(wdspTxModeFor(m));
            lyra::audio::applyTxRackBypass(m);
        });
        {
            const QString m0 = wdspEngine->mode();
            stream->setTxMode(wdspTxModeFor(m0));
            lyra::audio::applyTxRackBypass(m0);
        }
        // PureSignal lock-out follows the Mode combo (focused RX),
        // not only RX1/TXA (DIGU/DIGL/DRM/CWL/CWU/FM).
        auto pushPsDigitalFromUi = [stream, prefs]() {
            const bool rx2 = stream->subEnabled() && stream->focusedRx() == 2;
            stream->setPsUiMode(rx2 ? prefs->modeRx2() : prefs->mode());
        };
        QObject::connect(prefs, &lyra::ui::Prefs::modeChanged,
                         stream, pushPsDigitalFromUi);
        QObject::connect(prefs, &lyra::ui::Prefs::modeRx2Changed,
                         stream, pushPsDigitalFromUi);
        QObject::connect(stream, &lyra::ipc::HL2Stream::focusedRxChanged,
                         stream, pushPsDigitalFromUi);
        QObject::connect(stream, &lyra::ipc::HL2Stream::subEnabledChanged,
                         stream, pushPsDigitalFromUi);
        pushPsDigitalFromUi();

        // Prefs.mode -> WdspEngine.mode: the startup value is primed
        // before openRx1() above; this connect carries later changes
        // (TCI / CAT / memory / console, all of which write
        // Prefs.mode).  setMode() no-ops on an unchanged value, so it
        // never double-applies against the QML binding.
        QObject::connect(prefs, &lyra::ui::Prefs::modeChanged,
                         wdspEngine, [prefs, wdspEngine]() {
            wdspEngine->setMode(prefs->mode());
        });
        QObject::connect(prefs, &lyra::ui::Prefs::modeRx2Changed,
                         wdspEngine, [prefs, wdspEngine]() {
            wdspEngine->setModeRx2(prefs->modeRx2());
        });
        QObject::connect(prefs, &lyra::ui::Prefs::rx2BandwidthChanged,
                         wdspEngine, [prefs, wdspEngine]() {
            wdspEngine->setBandwidthRx2(prefs->rx2Bandwidth());
        });

        // Digital-mode TX-drive reduction — forward the operator
        // Prefs (Settings → TX → Digital modes) to the wire layer,
        // which applies the transient scale in applyTxPower_ only
        // while keyed in DIGU/DIGL.  Mode-edge re-apply is already
        // handled by setTxMode's applyTxPower_ call, so this only
        // needs to track the two Prefs (+ the persisted startup value).
        // Status-bar notice when the scale is actually live: sliders
        // stay at 100% by design, so without this the cut is invisible.
        {
            auto pushDigitalDrive = [prefs, stream]() {
                stream->setDigitalDriveEnabled(prefs->digitalDriveEnabled());
                stream->setDigitalDrivePct(prefs->digitalDrivePct());
            };
            auto announceDigitalDrive = [prefs, host]() {
                if (!prefs->digitalDriveEnabled()) return;
                const QString m = prefs->mode().toUpper();
                if (m != QLatin1String("DIGU")
                    && m != QLatin1String("DIGL"))
                    return;
                const int pct = prefs->digitalDrivePct();
                if (pct >= 100) return;
                if (auto *sb = host->statusBus()) {
                    sb->show(QObject::tr(
                        "Digital TX drive is at %1% of the Drive/Tune "
                        "sliders (Settings → TX → Digital modes). "
                        "The sliders stay at 100%.")
                                 .arg(pct),
                             8000);
                }
            };
            QObject::connect(prefs, &lyra::ui::Prefs::digitalDriveEnabledChanged,
                             stream, pushDigitalDrive);
            QObject::connect(prefs, &lyra::ui::Prefs::digitalDrivePctChanged,
                             stream, pushDigitalDrive);
            QObject::connect(prefs, &lyra::ui::Prefs::modeChanged,
                             host, announceDigitalDrive);
            QObject::connect(prefs, &lyra::ui::Prefs::digitalDriveEnabledChanged,
                             host, announceDigitalDrive);
            QObject::connect(prefs, &lyra::ui::Prefs::digitalDrivePctChanged,
                             host, announceDigitalDrive);
            pushDigitalDrive();
            announceDigitalDrive();
        }
}

void ctuneAndTxBandpass(lyra::ipc::HL2Stream *stream, lyra::ui::Prefs *prefs,
                        lyra::dsp::WdspEngine *wdspEngine)
{
        // #174 CTUNE Stage 2 — feed the C++ edge model its display
        // context: the live display span (zoom) + the signed RX filter
        // passband edges (mode-dependent).  pushEffectiveRxFreq uses
        // these for Thetis's smooth-scroll / bCanFitInView / re-center.
        {
            auto pushCtuneSpan = [stream, wdspEngine]() {
                stream->setCtuneDisplaySpanHz(
                    static_cast<double>(wdspEngine->spanHz()));
            };
            QObject::connect(wdspEngine, &lyra::dsp::WdspEngine::spanChanged,
                             stream, pushCtuneSpan);
            pushCtuneSpan();

            auto pushCtuneFilters = [stream, prefs, wdspEngine]() {
                const int fl = prefs->filterLow();    // low-cut magnitude (Hz)
                const int bw = prefs->rxBandwidth();  // high-cut magnitude (Hz)
                const QString m = wdspEngine->mode().toUpper();
                int lo, hi;
                if (m == QStringLiteral("LSB") || m == QStringLiteral("DIGL")
                    || m == QStringLiteral("CWL")) {
                    lo = -bw; hi = -fl;               // lower sideband
                } else if (m == QStringLiteral("AM") || m == QStringLiteral("SAM")
                    || m == QStringLiteral("DSB") || m == QStringLiteral("FM")) {
                    lo = -bw; hi = bw;                // symmetric (double-sideband)
                } else {
                    lo = fl; hi = bw;                 // USB / DIGU / CWU upper
                }
                stream->setCtuneFilterEdges(lo, hi);
            };
            QObject::connect(prefs, &lyra::ui::Prefs::filterLowChanged,
                             stream, pushCtuneFilters);
            QObject::connect(prefs, &lyra::ui::Prefs::rxBandwidthChanged,
                             stream, pushCtuneFilters);
            QObject::connect(wdspEngine, &lyra::dsp::WdspEngine::modeChanged,
                             stream, pushCtuneFilters);
            pushCtuneFilters();
        }

        // TX bandpass.  High edge = Prefs.txBandwidth, low edge =
        // Prefs.txFilterLow.  setTxBandpass feeds TxControl.
        // Without this the TX filter is stuck at the channel's
        // create-time default (~200..3100 Hz ≈ "3K") no matter
        // what the operator picks — wire BOTH edges live AND push
        // once now (AFTER the setTxMode push above, so the
        // operator's high edge wins over the 3100 default the
        // mode push re-signed).
        auto pushTxBandpass = [stream, prefs]() {
            stream->setTxBandpass(prefs->txFilterLow(),
                                  prefs->txBandwidth());
        };
        QObject::connect(prefs, &lyra::ui::Prefs::txBandwidthChanged,
                         stream, pushTxBandpass);
        QObject::connect(prefs, &lyra::ui::Prefs::txFilterLowChanged,
                         stream, pushTxBandpass);
        pushTxBandpass();
}

void rxFilterLow(lyra::ui::Prefs *prefs, lyra::dsp::WdspEngine *wdspEngine)
{
        // Task #53 — shared filterLow also drives the RX bandpass.
        // WdspEngine.setFilterLowHz triggers an internal
        // recomputePassband + applyModeFilter (live, no channel
        // restart).  Initial push: pull the persisted Prefs value
        // ONCE so the freshly-opened RX channel uses it instead of
        // WdspEngine::filterLow_'s create-time 100 Hz default.
        QObject::connect(prefs, &lyra::ui::Prefs::filterLowChanged,
                         wdspEngine, [wdspEngine, prefs]() {
            if (wdspEngine->bandReplay()) return;   // for the live band, at Live
            wdspEngine->setFilterLowHz(prefs->filterLow());
        });
        wdspEngine->setFilterLowHz(prefs->filterLow());
}

} // namespace lyra::engine::wiring
