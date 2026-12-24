// Lyra — MCP CW transcript: what the CW decoder has decoded, kept for
// list_decodes.  See McpCwTranscript.h.
//
// Both engines stream newly committed text: the classic decoder one unit at
// a time, Deep CW its next committed characters (cwDeepCwText,
// DeepCwDecoder.h).  So each is appended as it comes, as the console's CW
// decoder panel does, and an engine switch marks a seam the same way.

#include "mcp/McpCwTranscript.h"

#include "wdsp_engine.h"

namespace lyra::mcp {

using lyra::dsp::WdspEngine;

namespace {

// The console's seam between two engines' text (CwDecoderModel.swift).
const QString kSeam = QStringLiteral(" \u2022 ");

// Drops the oldest characters past max, never half a surrogate pair.
void keepNewest(QString &s, int max)
{
    if (s.size() <= max) return;
    s.remove(0, s.size() - max);
    if (!s.isEmpty() && s.front().isLowSurrogate()) s.remove(0, 1);
}

bool hasVisible(const QString &s)
{
    for (const QChar c : s)
        if (!c.isSpace()) return true;
    return false;
}

}  // namespace

CwTranscript::CwTranscript(WdspEngine *engine, QObject *parent)
    : QObject(parent)
{
    if (!engine) return;
    // The decoder emits from the audio and worker threads.  Queued, so the
    // text is only touched here, on the main thread, in the order sent.
    connect(engine, &WdspEngine::cwDecodedChar, this,
            [this](const QString &ch, double) { append(ch); }, Qt::QueuedConnection);
    connect(engine, &WdspEngine::cwDeepCwText, this,
            [this](const QString &text) { append(text); }, Qt::QueuedConnection);
    // The WPM readout's own signal, from whichever engine runs
    // (WdspEngine::cwRxWpm() is the classic decoder's estimate alone).
    connect(engine, &WdspEngine::cwRxWpmChanged, this, [this](int wpm) { wpm_ = wpm; },
            Qt::QueuedConnection);
    // The operator A/Bs engines on one signal, so the copy stays and a seam
    // marks the switch.  Queued too, so it lands after the old engine's text.
    connect(engine, &WdspEngine::cwDecodeEngineChanged, this, [this]() {
        if (text_.isEmpty()) return;
        text_ += kSeam;
        keepNewest(text_, kMaxChars);
    }, Qt::QueuedConnection);
}

void CwTranscript::clear()
{
    text_.clear();
    first_ = QDateTime();
    last_ = QDateTime();
}

void CwTranscript::append(const QString &s)
{
    if (s.isEmpty()) return;
    const bool visible = hasVisible(s);
    // Word gaps before anything was heard are not worth keeping.
    if (text_.isEmpty() && !visible) return;
    text_ += s;
    keepNewest(text_, kMaxChars);
    if (!visible) return;
    const QDateTime now = QDateTime::currentDateTimeUtc();
    if (!first_.isValid()) first_ = now;
    last_ = now;
}

}  // namespace lyra::mcp
