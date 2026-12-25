// Lyra — TxController.  See TxController.h.

#include "engine/TxController.h"

#include "hl2_stream.h"

#include <QDebug>
#include <QStringList>

namespace lyra::engine {

using lyra::ipc::HL2Stream;

TxController::TxController(HL2Stream *stream, QObject *parent)
    : QObject(parent), stream_(stream)
{
    if (stream_) stream_->setTxEnabled(live_);
    qInfo().noquote() << "[txctl] console TX live=1 (on at launch)";
}

void TxController::setLive(bool on)
{
    if (on == live_) return;
    if (!on) releaseAll();
    live_ = on;
    if (stream_) stream_->setTxEnabled(on);
    qInfo().noquote() << "[txctl] console TX live=" << (on ? 1 : 0);
    emit liveChanged(on);
}

TxController::State TxController::state() const
{
    State s;
    if (!stream_) return s;
    s.moxActive = stream_->moxActive();
    s.tuneArmed = stream_->tuneEnabled();
    s.twoToneArmed = stream_->twoToneEnabled();
    s.vox = stream_->voxEnabled();
    return s;
}

TxController::Plan TxController::plan(Press p, const State &s)
{
    Plan out;
    auto add = [&out](Step st) { out.steps[out.count++] = st; };
    switch (p) {
    case Press::Mox:
        if (s.moxActive) add(Step::KeyMoxOff);
        else { add(Step::KeyMoxOn); out.keyDown = true; }
        break;
    case Press::Tune:
        if (s.moxActive) add(Step::KeyMoxOff);
        else { add(Step::TuneOn); add(Step::KeyMoxOn); out.keyDown = true; }
        break;
    case Press::TwoTone:
        if (s.moxActive) { add(Step::KeyMoxOff); add(Step::TwoToneOff); }
        // Today's button is disabled while Tune is armed and 2-Tone is not.
        else if (s.tuneArmed && !s.twoToneArmed) break;
        else { add(Step::TwoToneOn); add(Step::KeyMoxOn); out.keyDown = true; }
        break;
    case Press::Vox:
        if (s.vox) add(Step::VoxOff);
        else { add(Step::VoxOn); out.keyDown = true; }
        break;
    case Press::PttDown:
        // Pressed while already keyed (MOX, TUN, VOX): un-key, always allowed.
        if (s.moxActive) add(Step::KeyMoxOff);
        else { add(Step::KeyMoxOn); out.keyDown = true; }
        break;
    case Press::PttUp:
        // Unconditional: the wire may not report MOX yet on a quick tap.
        add(Step::KeyMoxOff);
        break;
    }
    return out;
}

QString TxController::describe(const Plan &plan)
{
    QStringList parts;
    for (int i = 0; i < plan.count; ++i) {
        switch (plan.steps[i]) {
        case Step::KeyMoxOn: parts << QStringLiteral("keyMox(1)"); break;
        case Step::KeyMoxOff: parts << QStringLiteral("keyMox(0)"); break;
        case Step::TuneOn: parts << QStringLiteral("armTune(1)"); break;
        case Step::TuneOff: parts << QStringLiteral("armTune(0)"); break;
        case Step::TwoToneOn: parts << QStringLiteral("armTwoTone(1)"); break;
        case Step::TwoToneOff: parts << QStringLiteral("armTwoTone(0)"); break;
        case Step::VoxOn: parts << QStringLiteral("setVox(1)"); break;
        case Step::VoxOff: parts << QStringLiteral("setVox(0)"); break;
        }
    }
    return parts.isEmpty() ? QStringLiteral("(nothing)") : parts.join(QStringLiteral("; "));
}

bool TxController::apply(Step s)
{
    if (!stream_) return false;
    switch (s) {
    case Step::KeyMoxOn:
        stream_->requestMox(true, lyra::ipc::HL2Stream::PttSource::Manual, gate_);
        break;
    case Step::KeyMoxOff: stream_->requestMox(false); break;
    case Step::TuneOn: return stream_->setTuneEnabled(true);
    case Step::TuneOff: stream_->setTuneEnabled(false); break;
    case Step::TwoToneOn: stream_->setTwoToneEnabled(true); break;
    case Step::TwoToneOff: stream_->setTwoToneEnabled(false); break;
    case Step::VoxOn: stream_->setVoxEnabled(true); break;
    case Step::VoxOff: stream_->setVoxEnabled(false); break;
    }
    return true;
}

void TxController::press(Press p, lyra::engine::txrules::Source gate)
{
    using namespace lyra::engine::txrules;
    const Plan pl = plan(p, state());
    // Ask the gate before arming TUNE / 2-Tone, so a refused key-down leaves
    // nothing armed for the next MOX to key.  keyDownRefusal covers live_:
    // the stream holds it as the gate's TX switch.
    const bool tune = p == Press::Tune;
    const Refusal r = (pl.keyDown && stream_) ? stream_->keyDownRefusal(gate, /*cw=*/false, tune)
                                              : Refusal::None;
    if (pl.count == 0) {
        qInfo().noquote() << "[txctl] refused: 2-Tone while Tune is armed";
    } else if (r != Refusal::None) {
        qInfo().noquote() << "[txctl] refused:" << describe(pl) << "(" << sourceName(gate) << ":"
                          << reasonText(r) << ")";
        stream_->noteKeyRefused(gate, r, tune);   // tells the operator
    } else {
        gate_ = gate;
        qInfo().noquote() << "[txctl] live:" << describe(pl);
        for (int i = 0; i < pl.count; ++i)
            if (!apply(pl.steps[i])) break;   // no MOX for a Tune that didn't come on
        gate_ = Source::Console;
    }
    emit pressed(p);
}

void TxController::releaseAll()
{
    releaseKeys();
    if (stream_ && stream_->voxEnabled()) {
        qInfo().noquote() << "[txctl] live: setVox(0) (release)";
        apply(Step::VoxOff);
    }
}

void TxController::releaseKeys()
{
    const State s = state();
    // keyIntentOrMox: a key-down still inside its TR delay, not yet moxActive.
    if (s.moxActive || (stream_ && stream_->keyIntentOrMox())) {
        qInfo().noquote() << "[txctl] live: keyMox(0) (release)";
        apply(Step::KeyMoxOff);
    }
    // On the air, the MOX-off edge disarms TUNE and 2-Tone (see the header).
    if (!s.moxActive) disarmTestSignals();
}

void TxController::disarmTestSignals()
{
    const State s = state();
    if (s.twoToneArmed) {
        qInfo().noquote() << "[txctl] live: armTwoTone(0) (release)";
        apply(Step::TwoToneOff);
    }
    if (s.tuneArmed) {
        qInfo().noquote() << "[txctl] live: armTune(0) (release)";
        apply(Step::TuneOff);
    }
}

}  // namespace lyra::engine
