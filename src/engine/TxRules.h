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
    bool elevenRxOnly = false;    // on 11 m, and this app only receives there
    bool bandReplay = false;      // RX1 plays an old band (recorder/BandReplay)
    bool cwDriveZero = false;     // CW at 0% drive on an HL2, which still sends power there
    bool keyHeld = false;         // the PA is held off for a key at the radio that is still down
    bool mcpAllowed = false;      // Allow transmit, and no Stop since
};

enum class Refusal { None, TxInhibit, Converting, XvtrRxOnly, ElevenRxOnly, BandReplay, TxOff, CwDriveZero, KeyHeld, McpNotAllowed };

// None when the source may key now.  Locks first (inhibit, convert, xvtr, 11 m,
// band replay), then the TX switch, then CW at 0% drive, then a key that is held down
// at the radio, then MCP's Allow transmit.
Refusal keyDownGate(Source source, const GateInput &in);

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

}  // namespace lyra::engine::txrules
