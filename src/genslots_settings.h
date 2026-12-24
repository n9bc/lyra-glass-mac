// Lyra — GEN slot settings: the catalog rows for the three general-coverage
// slots (ticket 04, the first subsystem on the typed settings catalog) and
// the load / save of one slot.  Keys are unchanged: gen/<n>/freq, mode,
// label, rxPort, lnaDb, autoLna.  Qt-free; GenSlots (genslots.h) uses it.
#pragma once

#include "core/Setting.h"

#include <optional>
#include <string>

namespace lyra::ui::gensettings {

// GEN1 WWV 10 MHz, GEN2 WWV 15 MHz, GEN3 1 MHz MW, all AM (old Lyra).
inline int defaultFreqHz(int slot)
{
    switch (slot) {
    case 1: return 10000000;
    case 2: return 15000000;
    case 3: return 1000000;
    default: return 0;
    }
}

inline lyra::core::SettingPattern<int, int> kFreq{
    "gen/{slot}/freq", [](const int &slot) { return defaultFreqHz(slot); }};
inline lyra::core::SettingPattern<std::string, int> kMode{"gen/{slot}/mode", std::string("AM")};
inline lyra::core::SettingPattern<std::string, int> kLabel{"gen/{slot}/label", std::string()};
// HL2 IO-board RX port: 0 RF1, 2 Alt RX (anything else reads as 0).
inline lyra::core::SettingPattern<int, int> kRxPort{"gen/{slot}/rxPort", 0};
// Unset until the operator (or Auto) first sets them on this slot.
inline lyra::core::SettingPattern<int, int> kLnaDb{"gen/{slot}/lnaDb", 0};
inline lyra::core::SettingPattern<bool, int> kAutoLna{"gen/{slot}/autoLna", false};

// One slot as GenSlots keeps it.
struct SlotValues {
    int freq = 0;
    std::string mode;
    std::string label;
    int rxPort = 0;                  // 0 or 2
    std::optional<int> lnaDb;        // unset: leave the live LNA alone
    std::optional<bool> autoLna;     // unset: leave the live Auto alone
};

SlotValues load(int slot);
// Writes every field; the optional ones only when set.
void save(int slot, const SlotValues &v);
// Forget the slot's LNA and Auto (back to unset).
void forgetGain(int slot);

} // namespace lyra::ui::gensettings
