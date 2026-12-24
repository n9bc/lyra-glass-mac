// Lyra — BandReplay: rewind the whole band, save it, play it again.
//
// While it is enabled and the radio runs it keeps the last three minutes of
// RX1's IQ (recorder/BandHistory).  A replay feeds that, or a saved file,
// into RX1 in place of the radio (recorder/IqTap), and the operator tunes
// inside it.
//
// The live receiver holds still meanwhile: the dial, centre, CTUN, RIT, split
// and mode of HL2Stream and Prefs do not change, so nothing that follows them
// (band memory, the radio's registers, TCI, QRV) hears of the replay.  The
// replay has a dial, mode and filter of its own, here, and only the engine is
// set to them.  HL2Stream refuses every key and every move until goLive(),
// which is the one way out: Live, the end of a file, a stopped radio, another
// IQ rate and quitting all go through it.
//
// Main thread, but for feedRadio().

#pragma once

#include "recorder/BandFiles.h"
#include "recorder/BandHistory.h"
#include "recorder/BandSource.h"

#include <QObject>
#include <QString>
#include <QTimer>

#include <atomic>
#include <memory>
#include <mutex>
#include <thread>
#include <vector>

namespace lyra::ipc { class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::ui  { class Prefs; }

namespace lyra::recorder {

class BandReplay : public QObject {
    Q_OBJECT
public:
    // dir: where saved stretches go, and what files() lists.
    BandReplay(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *engine, lyra::ui::Prefs *prefs,
               QString dir, QObject *parent = nullptr);
    ~BandReplay() override;

    // The IQ thread, each DDC0 block: into the history of the instance that is.
    static void feedRadio(int n, const double *iq);

    // Keep the history (off until a console that has the controls asks).
    void   setEnabled(bool on);
    bool   available() const;           // a replay can start: the radio runs
    double historySec() const;          // seconds there are to go back

    // ---- the replay ----
    bool active() const   { return source_ != nullptr; }
    bool fromFile() const { return active() && !path_.isEmpty(); }
    QString path() const  { return path_; }             // the file, or ""

    // To this many seconds before now; starts a replay, or moves a running one.
    bool rewind(double secondsBack);
    // Forward or back from where it is.  Past now is Live.
    void skip(double seconds);
    // To this many seconds from the start of the timeline.
    void seek(double seconds);
    bool openFile(const QString &path);
    void goLive();
    // Quitting: live again, and an unfinished save gets a few seconds more.
    void shutdown();

    struct Timeline {
        double length = 0, position = 0;    // seconds
        double back   = 0;                  // behind now; to the end in a file
        qint64 startUtcMs = 0, positionUtcMs = 0, endUtcMs = 0;     // 0 = not known
    };
    Timeline timeline() const;              // the history's too while nothing plays

    // ---- its receiver ----
    qint64  dialHz() const;
    qint64  centreHz() const;
    QString mode() const        { return mode_; }
    int     bandwidth() const   { return bandwidth_; }
    int     filterLow() const   { return filterLow_; }
    bool    tune(qint64 hz);                // false outside what was recorded
    void    setMode(const QString &mode);
    void    setBandwidth(int hz);
    void    setFilterLow(int hz);

    // ---- files ----
    // From this many seconds ago up to now.  The result is saved() or a message.
    bool save(double secondsBack);
    bool saveFromHere();                    // from the point heard, up to now
    bool saving() const { return saving_; }
    const std::vector<BandFile> &files() const { return files_; }
    void refreshFiles();

signals:
    void changed();                         // the replay, its receiver, saving
    void filesChanged();
    void saved(const QString &path);
    void message(const QString &text);      // for the operator

private:
    bool play(std::shared_ptr<BandSource> source, uint64_t at, const QString &path);
    void stopPlayer();
    void startPlayer(uint64_t at);
    bool centreIs(const BandMark &mark);    // player thread; true = the dial had to move
    void takeMark(const BandMark &mark);    // main: the dial and mode it names
    void applyMode(const QString &mode);
    void restartHistory();
    bool saveFrames(uint64_t from);
    bool covers(qint64 dial, qint64 centre) const;
    qint64 dialFrom(const BandMark &mark) const;    // its centre, if it names a dial out of reach

    lyra::ipc::HL2Stream  *stream_;
    lyra::dsp::WdspEngine *engine_;
    lyra::ui::Prefs       *prefs_;
    const QString          dir_;

    BandHistory       history_;
    bool              enabled_ = false;
    QTimer            settle_;              // the old rate's last blocks go by
    std::atomic<int>  liveMode_{-1};
    std::atomic<bool> onAir_{false};
    static std::atomic<BandReplay *> feeding_;

    std::shared_ptr<BandSource> source_;
    int     run_ = 0;                       // which play() a queued call is from
    int     rate_ = 0;
    int     liveRate_ = 0;
    QString path_;
    QString mode_;
    int     bandwidth_ = 0, filterLow_ = 0;
    mutable std::mutex tuneMtx_;            // main and player, never the IQ thread
    qint64  dial_ = 0, centre_ = 0;

    std::thread       saver_, lister_;
    std::atomic<bool> cancel_{false}, saverDone_{true};
    bool              saving_ = false, listing_ = false, listAgain_ = false;
    std::vector<BandFile> files_;
};

} // namespace lyra::recorder
