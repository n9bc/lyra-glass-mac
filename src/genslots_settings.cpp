// Lyra — GEN slot settings.  See genslots_settings.h.
#include "genslots_settings.h"

namespace lyra::ui::gensettings {

SlotValues load(int slot)
{
    SlotValues v;
    v.freq   = kFreq.at(slot).get();
    v.mode   = kMode.at(slot).get();
    v.label  = kLabel.at(slot).get();
    v.rxPort = kRxPort.at(slot).get() == 2 ? 2 : 0;
    if (const auto r = kLnaDb.at(slot); r.isSet())
        v.lnaDb = r.get();
    if (const auto r = kAutoLna.at(slot); r.isSet())
        v.autoLna = r.get();
    return v;
}

void save(int slot, const SlotValues &v)
{
    kFreq.at(slot).set(v.freq);
    kMode.at(slot).set(v.mode);
    kLabel.at(slot).set(v.label);
    kRxPort.at(slot).set(v.rxPort == 2 ? 2 : 0);
    if (v.lnaDb)
        kLnaDb.at(slot).set(*v.lnaDb);
    if (v.autoLna)
        kAutoLna.at(slot).set(*v.autoLna);
}

void forgetGain(int slot)
{
    kLnaDb.at(slot).reset();
    kAutoLna.at(slot).reset();
}

} // namespace lyra::ui::gensettings
