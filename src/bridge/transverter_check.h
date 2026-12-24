// Lyra — what a transverter slot may hold.  "xvtr.set" (settings_page_glass.cpp)
// asks this itself instead of trusting the page that sent the figures.
//
// A slot's locks (the radio's PA off, receive only) hold only where the slot
// covers the frequency, and XvtrSlots uses the first one that does.  So two
// slots that are on must never claim one frequency, and a slot must never
// cover what the radio tunes by itself.
//
// The Settings page checks the same things as they are typed
// (Observatory/Backend/Transverters.swift, TransverterDraft.problem): change
// both together.  Plain C++, no Qt.  Test: scratch/test_transverter_check.cpp

#pragma once

#include <cmath>
#include <initializer_list>
#include <string>
#include <vector>

namespace lyra::bridge::transverter {

struct Slot {
    int index = 0;
    bool enabled = false;
    // Saved by the operator, not one of the examples XvtrSlots starts with.
    bool setUp = false;
    std::string name;
    double low = 0, high = 0, lo = 0, error = 0;   // Hz
};

inline constexpr int kNameLimit = 12;
// The Hermes-Lite 2 samples at 76.8 MHz and hears nothing above half of that.
inline constexpr double kRadioLowHz = 100e3, kRadioHighHz = 38.4e6;
// The dial is a 32-bit number of hertz.
inline constexpr double kDialHighHz = 4294e6;
inline constexpr double kErrorLimitHz = 1e6;

// Empty when the slot can be saved, else why not.  `nameLength` is the name's
// length as XvtrSlots counts it.  `others` is every slot, this one included.
inline std::string problem(const Slot &s, int nameLength, const std::vector<Slot> &others)
{
    if (nameLength < 1) return "Give it a name for its button.";
    if (nameLength > kNameLimit) return "The name can have 12 characters at most.";
    for (double v : {s.low, s.high, s.lo, s.error})
        if (!std::isfinite(v) || std::abs(v) > 1e13) return "One of the frequencies can't be used.";
    // Off, it does nothing, so half a set of figures can be put by.
    if (!s.enabled) return {};
    if (!(s.low < s.high)) return "The band has to end above where it starts.";
    if (s.low < kRadioHighHz) return "The radio tunes below 38.4 MHz by itself, so the band has to start above that.";
    if (s.high > kDialHighHz) return "Lyra's dial stops at 4294 MHz.";
    if (std::abs(s.error) > kErrorLimitHz) return "The oscillator error can be 1 MHz at most.";
    if (s.lo < 0 || s.low - s.lo - s.error < kRadioLowHz) return "The transverter's oscillator has to be below the band it is for.";
    if (s.high - s.lo - s.error > kRadioHighHz) return "The radio stops at 38.4 MHz. Check the oscillator, or make the band narrower.";
    for (const Slot &o : others)
        if (o.index != s.index && o.enabled && o.low <= s.high && s.low <= o.high) {
            const std::string which = "It overlaps slot " + std::to_string(o.index + 1) + ", " + o.name;
            return which + (o.setUp ? ". Switch that one off or change the band."
                                    : ", an example that came with Lyra. Put your transverter in that slot instead.");
        }
    return {};
}

} // namespace lyra::bridge::transverter
