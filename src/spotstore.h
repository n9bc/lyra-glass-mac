// Lyra — DX-cluster spot store (TCI spots).
//
// Holds the spots pushed by a TCI client (SDRLogger+, cluster apps):
// each { callsign, mode, freqHz, ARGB colour, text }.  The panadapter
// draws them as colored callsign markers; clicking one tunes there and
// echoes `spot_activated` back to the TCI clients (so the logger can
// log the QSO).  Spots optionally age out after a lifetime, and the
// bank is capped (oldest dropped) to keep the display uncluttered.

#pragma once

#include "dxcc.h"

#include <QObject>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVector>

class QTimer;

namespace lyra::ipc { class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }

namespace lyra::ui {

class Prefs;

class SpotStore : public QObject {
    Q_OBJECT
    // Panadapter comets aim at new spots only while spots are shown.
    Q_PROPERTY(bool showSpots READ showSpots NOTIFY changed)
public:
    SpotStore(Prefs *prefs, lyra::ipc::HL2Stream *stream,
              lyra::dsp::WdspEngine *engine, QObject *parent = nullptr);

    // --- spot bus (source-agnostic) ---
    // `source` tags which feeder produced the spot ("tci" | "spothole" |
    // "telnet:<host>") so a source can be toggled off and its spots cleared
    // without touching the others.  TCI callers keep the default.
    void addSpot(const QString &call, const QString &mode, qint64 freqHz,
                 quint32 argb, const QString &text,
                 const QString &source = QStringLiteral("tci"),
                 const QString &continent = QString(),
                 const QString &spotter = QString());
    void deleteSpot(const QString &call);
    // CW Skim no longer hears <call> (its Skim spot aged out): a spot only
    // CW Skim made goes; a cluster spot for the same call stays, back in its
    // own colour.
    void endSkim(const QString &call);
    void clearAll();
    void clearSource(const QString &source);   // drop every spot from <source>

    // --- the Reverse Beacon Network's spots in place of the feeds' ---
    // While on, the display draws and tunes to <spots>, each call once, instead
    // of the bank's.  The feeds and the bank go on as before: allSpots() never
    // holds these.  What this station's CW Skim hears still shows, as Skim has
    // its own switch.  Call it again with the whole list whenever that changes.
    struct RbnSpot { QString call; qint64 freqHz; QString text, spotter; qint64 addedMs; };
    void showRbn(bool on, const QVector<RbnSpot> &spots = {});

    // --- worked spots (SDRLogger+ over the Combo link) ---
    // SDRLogger+ is the only judge of "worked" (a dupe in the running
    // contest, otherwise worked on this band).  setWorked marks <call> worked
    // (or not) on the amateur band holding freqHz; with a mode, only in that
    // mode (CW / phone / data), for a contest that counts modes apart; with
    // none, in every mode.  It also covers spots that arrive later.  Spots
    // carry it as "worked" in spotsInSpan.  clearWorked forgets them all
    // (the Combo link went off).
    void setWorked(const QString &call, qint64 freqHz, const QString &mode, bool worked);
    void clearWorked();

    // --- the logbook's verdicts (Lyra's own logger) ---
    // status for <call> on the band holding freqHz: 0 nothing to say, 1 new
    // DXCC, 2 new band, 3 worked.  Kept apart from setWorked, so the Combo
    // link going off clears none of it.  It covers spots that arrive later;
    // the logger sets 0 when a spot goes, so this holds no more than the bank.
    // Spots carry it as "need" (1 or 2) and in "worked" (3).
    void setLogStatus(const QString &call, qint64 freqHz, int status);

    // --- QML / panadapter ---
    // Spots within [center±span/2]: { call, freqHz, color (#AARRGGBB),
    // mode, text, addedMs, worked, need }.  Empty when display is disabled.  The Swift
    // console passes applyDisplayMax false: it applies displayMax itself, so
    // the labels it has no room for can give way in its own order and be
    // counted.
    Q_INVOKABLE QVariantList spotsInSpan(double centerHz, double spanHz,
                                         bool applyDisplayMax = true) const;
    // Every spot the bank keeps, newest (last spotted) first, with none of
    // the display's filters or caps: { call, mode, freqHz, text, country,
    // continent, source, addedMs, firstSeenMs, worked, need } (ms since the epoch).  For
    // readers that list the bank, such as the MCP list_dx_cluster tool.
    // "tuneHz" is where activateOwn() goes: freqHz, or where CW Skim hears it.
    QVariantList allSpots() const;
    // True if <call> currently has a live spot (RBN / cluster / TCI), used to
    // highlight a decoded callsign the moment it's a real, spotted station.
    Q_INVOKABLE bool isSpotted(const QString &call) const;
    // isSpotted, but only if the spot sits near the currently tuned CW
    // carrier.  The decode panel copies the station under the cursor, so a
    // decode garble that happens to equal some call spotted on another
    // band/frequency must NOT count ("M5N" false-green, 2026-07-16).
    Q_INVOKABLE bool isSpottedHere(const QString &call) const;
    // Click-to-tune: tune to <call>'s spot (mode + freq) and emit
    // spotActivated so the TCI layer can echo it to clients.
    Q_INVOKABLE void activate(const QString &call);
    // activate() for the bank's own spot of <call>, whatever the display draws
    // in its place: it goes to that spot's "tuneHz" in allSpots().
    void activateOwn(const QString &call);
    // With this on, activate() also sets split where the spot's comment asks
    // for one ("UP 2", see SpotSplit.h) and turns any split off where it
    // doesn't.  It never keys, and leaves split alone while transmitting.
    void setSplitFromSpots(bool on) { splitFromSpots_ = on; }

    // --- settings (persisted "spots/...") ---
    bool showSpots() const   { return show_; }
    int  maxSpots() const    { return max_; }
    int  lifetimeSec() const { return lifetimeSec_; }
    bool highlightOwn() const     { return highlightOwn_; }
    QString highlightColor() const { return highlightColor_; }
    bool notifyOwn() const        { return notifyOwn_; }
    int  notifyCooldownMin() const { return notifyCooldownMin_; }
    bool flashNew() const         { return flashNew_; }
    QString flashColor() const    { return flashColor_; }
    // Skim spots (source "skimmer") and any spot whose call CW Skim still
    // hears are drawn in this colour, whatever the colour mode (#RRGGBB).
    QString skimColor() const     { return skimColor_; }
    int  flashSec() const         { return flashSec_; }
    // Mode display filter: comma-separated whitelist (blank = all).  "CW" →
    // CW/CWU/CWL, "SSB" → USB/LSB, "DIGI" → FT8/FT4/RTTY/… etc.  Display-only;
    // the bus keeps every spot, the overlay just hides filtered modes.
    QString modeFilter() const    { return modeFilter_.join(QLatin1Char(',')); }
    // Region display filter: comma-separated continent codes (NA/EU/AS/SA/AF/OC)
    // and/or ISO-2 country codes (US/CA/DE…, the codes shown on the markers).
    // Blank = all.  A spot is shown if any token matches its continent or country.
    QString regionFilter() const  { return regionFilter_.join(QLatin1Char(',')); }
    // Marker colouring: 0 = source/client colour (default), 1 = single custom
    // colour, 2 = by mode, 3 = by region (continent), 4 = by country (DXCC).
    int     colorMode() const     { return colorMode_; }
    QString singleColor() const   { return singleColor_; }
    bool    legendOn() const      { return legendOn_; }
    // [{label,color}] for the active colour mode (empty when no legend applies).
    Q_INVOKABLE QVariantList legendEntries() const;
    // Clutter caps (§5.4): max spots drawn at once (0 = unlimited); max spots
    // per frequency bucket before collapsing to a "+K more" badge (0 = off);
    // bucket width in Hz.
    int  displayMax() const { return displayMax_; }
    int  bucketMax() const  { return bucketMax_; }
    int  bucketHz() const   { return bucketHz_; }
    void setDisplayMax(int n);
    void setBucketMax(int n);
    void setBucketHz(int hz);
    void setShowSpots(bool on);
    void setMaxSpots(int n);
    void setLifetimeSec(int s);
    void setHighlightOwn(bool on);
    void setHighlightColor(const QString &hex);
    void setNotifyOwn(bool on);
    void setNotifyCooldownMin(int min);
    void setFlashNew(bool on);
    void setFlashColor(const QString &hex);
    void setSkimColor(const QString &hex);
    void setFlashSec(int s);
    void setModeFilter(const QString &csv);
    void setRegionFilter(const QString &csv);
    void setColorMode(int m);
    void setSingleColor(const QString &hex);
    void setLegendOn(bool on);

signals:
    void changed();   // bank changed → panadapter re-queries
    // A callsign not already in the bank was just added (a re-spot does not
    // fire).  Emitted after changed(), so spotsInSpan() already includes it;
    // the panadapter aims a comet at it.
    void spotArrived(const QString &call);
    void spotActivated(const QString &call, const QString &mode,
                       qint64 freqHz, quint32 argb);
    // The operator's own callsign was just spotted (rate-limited by the
    // re-notify cooldown).  MainWindow turns this into a toast.
    void ownCallSpotted(const QString &call, const QString &mode,
                        qint64 freqHz, const QString &text);

private:
    struct Spot {
        QString call, mode, text, country;   // country = ISO-2 (DXCC), "" if unknown
        QString continent;                   // "NA"/"EU"/... ("" if unknown)
        QString source;                      // feeder tag ("tci" | "spothole" | ...)
        QString spotter;                     // who reported it ("W3LPL", "K1TTT-#"), "" if the source has none
        qint64  freqHz = 0;
        quint32 argb   = 0xFFFFD700;   // gold default
        qint64  added  = 0;            // ms epoch of LAST spot (drives age/freshness)
        qint64  firstSeen = 0;         // ms epoch first seen (drives flash; survives re-spot)
        bool    skimHeard = false;     // CW Skim hears this call now (Skim colour wins)
        qint64  skimFreqHz = 0;        // where CW Skim hears it
    };
    int  indexOf(const QString &call) const;
    QVector<Spot> shownSpots() const;            // what the display draws from
    void tuneTo(Spot sp);
    void enforceCap();
    void onAgeTick();
    void onFlashTick();              // repaint pulse while a spot is flashing
    bool anyFlashing(qint64 nowMs) const;
    bool modeShown(const QString &mode) const;   // mode-filter test (overlay)
    bool regionShown(const Spot &sp) const;      // region (continent/country) test
    bool isWorked(const Spot &sp) const;         // setWorked, or the logbook's 3
    int  need(const Spot &sp) const;             // the logbook's 1 / 2, else 0
    QString colorFor(const Spot &sp) const;      // marker colour for the active mode
    static QString lyraModeFor(const QString &tciMode, qint64 freqHz);

    Prefs                 *prefs_  = nullptr;
    lyra::ipc::HL2Stream  *stream_ = nullptr;
    lyra::dsp::WdspEngine *engine_ = nullptr;
    DxccLookup             dxcc_;
    QVector<Spot>         spots_;
    QVector<Spot>         rbn_;                  // showRbn
    bool                  rbnShown_ = false;
    QTimer               *ageTimer_ = nullptr;
    QTimer               *flashTimer_ = nullptr;
    qint64                tStart_ = 0;

    bool show_        = true;
    bool splitFromSpots_ = false;
    int  max_         = 200;
    int  lifetimeSec_ = 0;     // 0 = never expire
    bool    highlightOwn_   = true;
    QString highlightColor_ = QStringLiteral("#ff4081");   // magenta-pink
    bool    notifyOwn_         = false;   // toast when my call is spotted
    int     notifyCooldownMin_ = 10;      // re-notify no sooner than this
    qint64  lastNotify_        = 0;       // ms epoch of the last toast
    // #172 — "flash new spots": a freshly-arrived spot renders in
    // flashColor_ for flashSec_ seconds to draw the eye, then settles to
    // its normal cluster colour.  flashTimer_ pulses changed() while any
    // spot is inside the window so the panadapter re-queries and the
    // flash decays without waiting for the next spot / age event.
    bool    flashNew_   = false;
    QString flashColor_ = QStringLiteral("#ffeb3b");   // amber-yellow
    QString skimColor_  = QStringLiteral("#00e5ff");   // cyan (CW Skim)
    int     flashSec_   = 8;
    QStringList modeFilter_;   // uppercased whitelist; empty = show all modes
    QStringList regionFilter_; // continent + ISO-country tokens; empty = all
    int     colorMode_   = 0;                          // 0 = source/client colour
    QString singleColor_ = QStringLiteral("#66bb6a");  // green (Single mode)
    bool    legendOn_    = false;
    int     displayMax_  = 30;     // max spots drawn at once (0 = unlimited)
    // Worked stations: "CALL|band" → mode families ("CW" / "PH" / "DATA"),
    // or "*" for every mode.  Session-only; SDRLogger+ resends as it logs.
    QHash<QString, QSet<QString>> worked_;
    // The logbook's status per "CALL|band" (setLogStatus); zeros are not kept.
    QHash<QString, int> logStatus_;
    int     bucketMax_   = 3;      // max per frequency bucket (0 = off)
    int     bucketHz_    = 500;    // bucket width (Hz)
};

} // namespace lyra::ui
