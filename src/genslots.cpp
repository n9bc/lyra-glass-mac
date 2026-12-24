// Lyra — GEN general-coverage slots.  See genslots.h.

#include "genslots.h"

#include "genslots_settings.h"
#include "hl2_stream.h"
#include "prefs.h"

#include <algorithm>

namespace lyra::ui {

GenSlots::GenSlots(Prefs *prefs, lyra::ipc::HL2Stream *stream, QObject *parent)
    : QObject(parent), prefs_(prefs), stream_(stream) {
    // Keys and defaults: genslots_settings.h.
    for (int n = 1; n <= 3; ++n) {
        const gensettings::SlotValues v = gensettings::load(n);
        slots_[n].freq    = v.freq;
        slots_[n].mode    = QString::fromStdString(v.mode);
        slots_[n].label   = QString::fromStdString(v.label);
        slots_[n].rxPort  = v.rxPort;
        slots_[n].lnaDb   = v.lnaDb;
        slots_[n].autoLna = v.autoLna;
    }
    if (stream_) {
        connect(stream_, &lyra::ipc::HL2Stream::rx1FreqChanged,
                this, &GenSlots::onFreqChanged);
        connect(stream_, &lyra::ipc::HL2Stream::hl2RxPortChanged,
                this, &GenSlots::onHl2RxPortChanged);
        connect(stream_, &lyra::ipc::HL2Stream::lnaSetByOperator,
                this, &GenSlots::onLnaSetByOperator);
        connect(stream_, &lyra::ipc::HL2Stream::autoLnaChanged,
                this, &GenSlots::onAutoLnaChanged);
    }
    if (prefs_)
        connect(prefs_, &Prefs::modeChanged, this, &GenSlots::onModeChanged);
}

double GenSlots::slotFreq(int n) const  { return valid(n) ? double(slots_[n].freq) : 0.0; }
QString GenSlots::slotMode(int n) const { return valid(n) ? slots_[n].mode  : QString(); }
QString GenSlots::slotLabel(int n) const{ return valid(n) ? slots_[n].label : QString(); }

void GenSlots::recall(int n) {
    if (!valid(n)) return;
    if (stream_ && stream_->txBlocksBandJump(quint32(slots_[n].freq))) return;
    active_ = n;
    // applying_ spans the whole recall: the freq write below may land
    // inside a ham/BC/CB band, in which case BandMemory::applyBand pushes
    // THAT band's RF1/Alt + LNA synchronously from rx1FreqChanged — the
    // note handlers must not record those into this slot.
    applying_ = true;
    // Freq first, then mode (see TimeStations::tune) — so leaving the
    // current band doesn't clobber its saved mode with this slot's mode.
    if (stream_) stream_->setRx1FreqHz(quint32(slots_[n].freq));
    if (prefs_ && !slots_[n].mode.isEmpty()) prefs_->setMode(slots_[n].mode);
    // Last, so the slot's stored RF1/Alt + LNA win over anything
    // BandMemory applied in response to the freq write (#24).
    applyStoredGain(n);
    applying_ = false;
    emit activeChanged();
}

void GenSlots::applyStoredGain(int n) {
    if (!valid(n) || !stream_) return;
    // Auto before LNA (as BandMemory / XvtrSlots do) so an Auto-off
    // restore does not immediately walk the stored number.  Unlike Xvtr
    // chips, an unset Auto / LNA leaves the live state alone: GEN slots
    // are HF, so there is no "HF Auto must not follow you" reason to
    // force Auto off on a slot the operator has never adjusted.
    if (slots_[n].autoLna.has_value()) {
        const bool autoOn = *slots_[n].autoLna;
        stream_->setAutoLna(autoOn, /*armAcquire=*/autoOn);
    }
    if (slots_[n].lnaDb.has_value()) {
        stream_->setLnaGainDb(std::clamp(*slots_[n].lnaDb,
                                         lyra::ipc::HL2Stream::kLnaMinDb,
                                         lyra::ipc::HL2Stream::kLnaMaxDb));
    }
    // Unset = RF1, same default as BandMemory / XvtrSlots.  REG 11 on the
    // wire stays 0 or 2 only — setHl2RxPort clamps.
    stream_->setHl2RxPort(slots_[n].rxPort == 2 ? 2 : 0);
}

void GenSlots::deactivate() {
    if (active_ != 0) { active_ = 0; emit activeChanged(); }
}

void GenSlots::onFreqChanged() {
    if (active_ == 0 || !stream_) return;
    slots_[active_].freq = int(stream_->rx1FreqHz());   // remember where you are
    persist(active_);
}

void GenSlots::onModeChanged() {
    if (active_ == 0 || !prefs_) return;
    slots_[active_].mode = prefs_->mode();
    persist(active_);
}

// While a GEN slot is active it owns the VFO — tuning around updates the
// slot's freq (onFreqChanged), so a live RF1/Alt or LNA change belongs to
// the slot too.  Leaving via a band / TIME / Mem / Xvtr button calls
// deactivate() first, so those never land here.
void GenSlots::onHl2RxPortChanged() {
    if (applying_ || active_ == 0 || !stream_) return;
    const int p = stream_->hl2RxPort() == 2 ? 2 : 0;
    if (slots_[active_].rxPort == p) return;
    slots_[active_].rxPort = p;
    persist(active_);
}

void GenSlots::onLnaSetByOperator(int db) {
    if (applying_ || active_ == 0 || !stream_) return;
    db = std::clamp(db, lyra::ipc::HL2Stream::kLnaMinDb,
                    lyra::ipc::HL2Stream::kLnaMaxDb);
    if (slots_[active_].lnaDb == db) return;
    slots_[active_].lnaDb = db;
    persist(active_);
}

void GenSlots::onAutoLnaChanged() {
    if (applying_ || active_ == 0 || !stream_) return;
    const bool on = stream_->autoLna();
    if (slots_[active_].autoLna == on) return;
    slots_[active_].autoLna = on;
    persist(active_);
}

void GenSlots::resetSlot(int n) {
    if (!valid(n)) return;
    slots_[n].freq  = gensettings::kFreq.at(n).defaultValue();
    slots_[n].mode  = QString::fromStdString(gensettings::kMode.at(n).defaultValue());
    slots_[n].label.clear();
    slots_[n].rxPort = 0;
    slots_[n].lnaDb.reset();
    slots_[n].autoLna.reset();
    gensettings::forgetGain(n);
    persist(n);
    emit slotChanged(n);
    if (active_ == n) recall(n);   // re-tune to the restored default
}

void GenSlots::setLabel(int n, const QString &label) {
    if (!valid(n)) return;
    slots_[n].label = label.left(30);
    persist(n);
    emit slotChanged(n);
}

void GenSlots::persist(int n) const {
    gensettings::SlotValues v;
    v.freq    = slots_[n].freq;
    v.mode    = slots_[n].mode.toStdString();
    v.label   = slots_[n].label.toStdString();
    v.rxPort  = slots_[n].rxPort;
    v.lnaDb   = slots_[n].lnaDb;
    v.autoLna = slots_[n].autoLna;
    gensettings::save(n, v);
}

} // namespace lyra::ui
