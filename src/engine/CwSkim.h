// Lyra — CW Skim service (see CONTEXT.md: CW Skim).
//
// The main-thread side of CW Skim.  Owns the SkimWorker (attached to
// WdspEngine's RX1 IQ tap) and keeps it in step with the radio: on/off
// (persisted "cwSkim/enabled", off by default), the skim span (RX1's centre
// and IQ rate against the US band plan's CW segments), transmit (pauses on
// MOX or CW keying, resumes on unkey) and the Known calls list.  About ten
// times a second it publishes the Skim rows and Skim spots, and puts the
// Skim spots on the spot bus (SpotStore, source "skimmer", mode CW).
//
// Main thread only.  Never deleted (EngineHost owns it), so the worker it
// attached to the engine outlives the RX thread.
#pragma once

#include <QHash>
#include <QObject>
#include <QString>
#include <QVector>

#include <functional>
#include <memory>
#include <vector>

class QTimer;
namespace lyra::ipc { class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::dsp::skim { class SkimWorker; }
namespace lyra::ui { class Prefs; class SpotStore; }

namespace lyra::engine {

class CwSkim : public QObject {
    Q_OBJECT
public:
    struct Row {
        int     id = 0;
        double  freqHz = 0;
        float   snrDb = 0;
        int     wpm = 0;
        QString text;
        qint64  firstSeenMs = 0;
        qint64  lastHeardMs = 0;
    };
    // One column of the Live tab's waterfall (SkimColumn).
    struct Column {
        qint64             serial = 0;
        double             lowHz = 0;
        double             binHz = 0;
        std::vector<float> db;      // dB over the noise floor, lowest frequency first
    };
    struct Spot {
        QString call;
        double  freqHz = 0;
        float   snrDb = 0;
        int     wpm = 0;
        qint64  lastHeardMs = 0;
    };

    // centreHz: RX1's DDC0 centre right now (IqSession::currentCenterHz).
    // playback: IQ playback owns RX1 (decode every window, skip nothing).
    CwSkim(lyra::ui::Prefs *prefs, lyra::ipc::HL2Stream *stream,
           lyra::dsp::WdspEngine *engine, lyra::ui::SpotStore *spots,
           std::function<qint64()> centreHz, bool playback, QObject *parent = nullptr);
    ~CwSkim() override;

    bool enabled() const { return enabled_; }
    void setEnabled(bool on);

    // "off", "loading", "model not found", "outside CW segment",
    // "paused for TX" or "skimming".
    QString status() const { return status_; }

    QVector<Row>  rows() const  { return rows_; }
    QVector<Spot> spots() const { return spots_; }

    // What the Live tab centres on: RX1's carrier (the dial plus the CW
    // pitch, as a Skim row's frequency is), and the skim span (0, 0 when
    // outside the CW segment).
    double vfoHz() const       { return vfoHz_; }
    double spanLowHz() const   { return spanLowHz_; }
    double spanHighHz() const  { return spanHighHz_; }
    // The Skim colour setting ("#rrggbb"), for the Live tab's callsigns.
    QString skimColor() const;

    // The Live tab's waterfall, while one is on screen: its speed, 0 when none
    // is.  At 0 it costs nothing, and columnsChanged() is never sent.
    void setColumnsPerSecond(double perSecond);
    // The columns after `serial`, oldest first (the last 120 are kept): a
    // reader that passes the last serial it has gets each once, however late.
    std::vector<Column> columnsAfter(qint64 serial) const;
    qint64 columnSerial() const;      // the newest one's
    // The Spectrum card's waterfall speed setting, for a waterfall that matches it.
    int spectrumRowsPerSecond() const;

    // A Skim row click: tune RX1 to the signal's carrier, in CWU unless the
    // operator is already in CW (the same rule as a Skim spot click).
    void tuneTo(double freqHz);

    // Quit path: stop the CW Skim thread.
    void shutdown();

signals:
    void enabledChanged();
    void statusChanged();
    void rowsChanged();
    void spotsChanged();
    // The VFO, the skim span or the Spectrum's waterfall speed changed.
    void liveChanged();
    // New waterfall columns to read (columnsAfter).
    void columnsChanged();

private:
    void tick();
    void updateSpan();
    void updateTransmitting();
    void refreshKnownCalls();
    void publish();
    void runColumnTimer();
    void columnTick();

    lyra::ui::Prefs *prefs_;
    lyra::ipc::HL2Stream *stream_;
    lyra::dsp::WdspEngine *engine_;
    lyra::ui::SpotStore *spotStore_;
    std::function<qint64()> centreHz_;
    std::unique_ptr<lyra::dsp::skim::SkimWorker> worker_;
    QTimer *timer_ = nullptr;
    QTimer *columnTimer_ = nullptr;   // only while a waterfall is on screen
    double columnsPerSecond_ = 0;
    qint64 columnSerial_ = 0;         // the last one columnsChanged() was sent for
    bool enabled_ = false;
    QString status_ = QStringLiteral("off");
    QVector<Row> rows_;
    QVector<Spot> spots_;
    double vfoHz_ = 0, spanLowHz_ = 0, spanHighHz_ = 0;
    QHash<QString, qint64> pushed_;   // Skim spots on the bus: call -> lastHeardMs pushed
    qint64 rowsStamp_ = 0;
    int knownTicks_ = 0;
};

} // namespace lyra::engine
