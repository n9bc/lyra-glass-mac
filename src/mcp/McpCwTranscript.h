// Lyra — MCP CW transcript: what the CW decoder has decoded, kept for
// list_decodes.
//
// The decoder keeps no transcript of its own.  Both engines stream newly
// committed text: the classic engine one unit at a time
// (WdspEngine::cwDecodedChar), Deep CW its next characters (cwDeepCwText).
// This keeps a rolling text of at most kMaxChars, newest at the end,
// whichever engine runs, with the console's seam where the engine changes,
// when it was first and last added to, and the decoder's last reported
// speed.  Main thread only (the decoder's signals arrive queued).

#pragma once

#include <QDateTime>
#include <QObject>
#include <QString>

namespace lyra::dsp { class WdspEngine; }

namespace lyra::mcp {

class CwTranscript : public QObject {
    Q_OBJECT
public:
    static constexpr int kMaxChars = 4000;

    explicit CwTranscript(lyra::dsp::WdspEngine *engine, QObject *parent = nullptr);

    QString text() const { return text_; }
    QDateTime firstHeardUtc() const { return first_; }
    QDateTime lastHeardUtc() const { return last_; }
    // The speed the decoder last reported (cwRxWpmChanged: the engine that
    // drives the console's WPM readout); 0 before any, or when unknown.
    int wpm() const { return wpm_; }
    void clear();

private:
    void append(const QString &s);

    QString text_;
    QDateTime first_;
    QDateTime last_;
    int wpm_ = 0;
};

}  // namespace lyra::mcp
