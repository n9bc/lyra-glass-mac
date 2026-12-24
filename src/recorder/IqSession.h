// Lyra — IQ capture / playback session control (drives recorder/IqTap).
//
// Started from launch environment variables, so a capture needs no UI yet:
//
//   LYRA_IQ_RECORD_SEC=<n>   once the radio streams and RX1 runs, record n
//                            seconds of raw RX1 IQ, then stop.  The file
//                            goes to ~/Lyra/Recordings/IQ (or
//                            LYRA_IQ_RECORD_DIR) as
//                            Lyra_IQ_<UTC>_<centerHz>Hz_<rate>sps.wav (float32)
//                            + .json, plus a _16bit.wav copy with an auxi
//                            chunk for other SDR apps.
//   LYRA_IQ_SPLIT_SEC=<n>    split the capture into back-to-back files of n
//                            seconds each (no gap between files), named
//                            ..._p01.wav, _p02.wav, ...
//   LYRA_IQ_RECORD_HZ=<hz>   tune RX1 there before the capture.
//   LYRA_IQ_RECORD_RATE=<sps> set the IQ rate (48000/96000/192000/384000)
//                            before the capture.  Both are saved settings,
//                            the same as tuning / picking the rate by hand.
//   LYRA_IQ_QUIT_WHEN_DONE=1 quit Lyra normally once the last file is saved.
//   LYRA_IQ_PLAYBACK=<path>  play that IQ WAV into RX1 instead of the radio:
//                            sets the IQ rate to the file's, tunes RX1 to the
//                            file's centre and locks CTUN there, so tuning
//                            the dial moves the receiver inside the recording.
//   LYRA_IQ_LOOP=0           play once instead of looping.
//   LYRA_CW_SKIM=1           turn CW Skim on at launch (engine/CwSkim.h), e.g.
//                            to watch it skim a playback.
//   LYRA_IQ_DEEPCW=1         when the capture or playback starts, turn the CW
//                            decoder on with the Deep CW engine.  RX1 must be
//                            in CW (CWU/CWL) for it to decode.
//
// Deep CW labels: whenever Deep CW decodes text while a capture or playback
// runs (by LYRA_IQ_DEEPCW or picked by hand), each committed run of text is
// appended to <file>.deepcw.jsonl beside the WAV (for a split capture, beside
// its first file), one JSON object per line:
//   {"t_s": 12.4, "pass": 1, "utc": "...", "rx1_hz": 7030000,
//    "cw_pitch_hz": 600, "text": "CQ DE "}
// t_s is the position in the file (playback) or capture (record) when Deep CW
// committed the text; the audio it decoded is about 1.3-2.4 s earlier (its
// commit delay).  pass counts loops of a playback (always 1 for a capture).
// So a recording plus its labels is CW audio with Deep CW's transcript.
//
// Every step logs an "[iq]" line (lyra-log.txt).  Receive only.

#pragma once

#include <QObject>
#include <QString>

#include <memory>

class QFile;
class QTimer;

namespace lyra::ipc  { class HL2Stream; }
namespace lyra::dsp  { class WdspEngine; }
namespace lyra::engine { class RxControls; }

namespace lyra::recorder {

class IqSession : public QObject {
    Q_OBJECT
public:
    IqSession(lyra::ipc::HL2Stream *stream, lyra::dsp::WdspEngine *engine,
              lyra::engine::RxControls *rx, QObject *parent = nullptr);
    ~IqSession() override;

    // Reads the environment and arms whatever it asks for.
    void startFromEnvironment();
    // Quit path: stop the player and close any capture cleanly.
    void shutdown();

    // RX1's DDC0 centre right now (CTUN centre when locked, else dial + RIT).
    qint64 currentCenterHz() const;

    // The file playing into RX1 ("" when none), and the Deep CW labels file
    // being written ("" when none).
    QString playbackPath() const;
    QString labelsPath() const;

private:
    void pollRecord();
    void pollPlayback();
    bool beginRecord();
    bool beginPlayback();
    // Deep CW labels (see above): armDeepCw applies LYRA_IQ_DEEPCW; the log
    // opens beside `wavPath` and closes with stopLabels.
    void armDeepCw();
    void startLabels(const QString &wavPath, bool playback);
    void writeLabel(const QString &text);
    void stopLabels();

    lyra::ipc::HL2Stream *stream_;
    lyra::dsp::WdspEngine *engine_;
    lyra::engine::RxControls *rx_;

    QTimer *recordTimer_ = nullptr;
    QTimer *playTimer_ = nullptr;
    int     recordSec_ = 0;
    int     streamingTicks_ = 0;
    int     splitSec_ = 0;
    qint64  wantHz_ = 0;
    int     wantRate_ = 0;
    bool    tuned_ = false;
    bool    quitWhenDone_ = false;
    int     filesLeft_ = 0;
    QString recordDir_;
    QString playPath_;
    bool    loop_ = true;
    bool    deepCw_ = false;            // LYRA_IQ_DEEPCW
    bool    labelsPlayback_ = false;
    std::unique_ptr<QFile> labels_;
    QMetaObject::Connection labelsConn_;
};

} // namespace lyra::recorder
