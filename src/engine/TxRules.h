// Lyra — TxRules: the key-down gate.  Every source that can key the radio asks
// keyDownGate() before it does, and gets the same answer for the same state.
//
// HL2Stream is the one place that asks (requestMox, the TCI TUNE arm, and the
// CW keyer's and serial CW key's entry points), so no source can key around it.
// Unkey is never asked about: there is no key-up overload, and every key-up
// passes.  Pure: no Qt objects, no engine pointer, its own unit test
// (scratch/test_tx_rules.cpp).

#pragma once

namespace lyra::engine::txrules {

// Who wants to key.  Console: the console's MOX, TUN, 2-Tone and Space PTT
// (also CAT TX, which keys as the console does).  Mcp: an MCP client's
// key-down through the transmit guard.
enum class Source {
    Console, Mcp, Tci, Cat, SerialPtt, FootSwitch, Vox, VoiceKeyer, CwKeyer,
    SerialCwKey, WaterfallId,
};

// A plain snapshot of what the gate looks at.
struct GateInput {
    bool txEnabled = false;       // the console's TX switch
    bool txInhibit = false;       // External TX Inhibit
    bool convertLockout = false;  // a recording converting to MP4
    bool xvtrRxOnly = false;      // the transverter slot for the TX frequency is RX-only
    bool xvtrOutside = false;     // xvtrTx(): VFO A is on a transverter, transmit on none
    bool xvtrShift = false;       // xvtrTx(): the repeater shift is on another transverter
    bool elevenRxOnly = false;    // on 11 m, and this app only receives there
    bool bandReplay = false;      // RX1 plays an old band (recorder/BandReplay)
    bool cwDriveZero = false;     // CW at 0% drive on an HL2, which still sends power there
    bool cwFilter = false;        // it keys CW, and cwNeedsOtherFilter()
    bool cwXit = false;           // and that only because of XIT
    bool keyHeld = false;         // the PA is held off for a key at the radio that is still down
    bool mcpAllowed = false;      // Allow transmit, and no Stop since
};

enum class Refusal { None, TxInhibit, Converting, XvtrRxOnly, XvtrOutside, XvtrShift, ElevenRxOnly, BandReplay,
                     TxOff, CwDriveZero, CwFilter, CwXit, KeyHeld, McpNotAllowed };

// None when the source may key now.  Locks first (inhibit, convert, xvtr, 11 m,
// band replay), then the TX switch, then CW at 0% drive, then CW's filter, then a key
// that is held down at the radio, then MCP's Allow transmit.
Refusal keyDownGate(Source source, const GateInput &in);

// In CW the radio keys itself, and the filter pins stay on VFO A's receive row.  That
// is the right low-pass filter only while VFO A and the transmit frequency use the same
// one.  Both by their transmit rows: a receive row has pins of its own (the N2ADR's
// high pass), so against a transmit row it would always differ.
constexpr bool cwNeedsOtherFilter(int vfoATxRow, int txRow) { return vfoATxRow != txRow; }
// Refused for that, whatever the operator has to change.
constexpr bool isCwFilter(Refusal r) { return r == Refusal::CwFilter || r == Refusal::CwXit; }

// The transverter slot a frequency is in, if any.
struct XvtrEnd {
    int slot = -1;                // none
    double offsetHz = 0;          // RF less this is what the radio sends
    bool paOff = false;
    bool rxOnly = false;

    constexpr bool sameSettings(const XvtrEnd &o) const
    {
        return offsetHz == o.offsetHz && paOff == o.paOff && rxOnly == o.rxOnly;
    }
};
// What the transverters say to transmitting.
struct XvtrTx {
    Refusal why = Refusal::None;
    bool paOff = false;           // the radio's own PA stays off
    constexpr bool operator==(const XvtrTx &) const = default;
    constexpr bool paHeldOff() const;   // for that, or as nothing may key at all
};
// VFO A's transverter is the one that is connected.  `dial` is the transmit frequency as it
// is shown, `sent` where the radio's oscillator is: a pitch off it in CW, and off it by the
// tone for Tune in the other modes, where the carrier is on the dial (`dialSent`).  Both
// have to be in a slot then, as the oscillator is only converted inside one.  `shift`: a
// repeater shift, which stays on one transverter; split may use two.
constexpr XvtrTx xvtrTx(const XvtrEnd &vfoA, const XvtrEnd &dial, const XvtrEnd &sent,
                        bool dialSent, bool shift)
{
    XvtrTx out;
    out.paOff = vfoA.paOff || dial.paOff || sent.paOff;
    const auto other = [&](const XvtrEnd &e) { return e.slot != vfoA.slot && !e.sameSettings(vfoA); };
    if (vfoA.rxOnly || dial.rxOnly || sent.rxOnly) out.why = Refusal::XvtrRxOnly;
    else if (vfoA.slot < 0) out.why = Refusal::None;
    else if (sent.slot < 0 || (dialSent && dial.slot < 0)) out.why = Refusal::XvtrOutside;
    else if (shift && (other(sent) || (dialSent && other(dial)))) out.why = Refusal::XvtrShift;
    return out;
}
constexpr bool isXvtr(Refusal r)
{
    return r == Refusal::XvtrRxOnly || r == Refusal::XvtrOutside || r == Refusal::XvtrShift;
}

constexpr bool XvtrTx::paHeldOff() const { return paOff || isXvtr(why); }
// Not under a carrier: a change that isn't allowed, or that gives the PA back.
constexpr bool xvtrChangeRefused(bool transmitting, XvtrTx now, XvtrTx after)
{
    return transmitting && (isXvtr(after.why) || (now.paHeldOff() && !after.paHeldOff()));
}

// The filter pins as they are used: VFO A's receive row, and the transmit frequency's
// transmit row.
struct FilterPins {
    int rx = 0;
    int tx = 0;
};
// A filter may not switch under power, so a change that moves either waits for receive.
constexpr bool filterChangeRefused(bool transmitting, FilterPins now, FilterPins after)
{
    return transmitting && (now.rx != after.rx || now.tx != after.tx);
}

// Whether a voice clip may still key, `loadMs` after the operator asked for it.
// Opening the file can block for as long as a macOS permission prompt stays
// up; by then nobody may be at the radio.
constexpr bool clipStillWanted(long long loadMs) { return loadMs <= 2000; }

// For the safety log: "TX: keying BLOCKED (<source>) — <reason>".
const char *reasonText(Refusal r);
const char *sourceName(Source s);
// For the operator: what to do about it.  Empty where another message says it (a
// band replay has its own signal, MCP answers its client).
const char *operatorText(Refusal r);
// KeyHeld, for the held key or foot switch itself: it has to be pressed anew.
const char *heldKeyText();
// A change that filterChangeRefused() refused.
const char *changeRefusedText();
// A change that xvtrChangeRefused() refused, and what was on the air was stopped.
const char *xvtrStoppedText();

}  // namespace lyra::engine::txrules
