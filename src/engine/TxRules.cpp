// Lyra — TxRules.  See TxRules.h.

#include "engine/TxRules.h"

namespace lyra::engine::txrules {

Refusal keyDownGate(Source source, const GateInput &in)
{
    if (in.txInhibit) return Refusal::TxInhibit;
    if (in.convertLockout) return Refusal::Converting;
    if (in.xvtrRxOnly) return Refusal::XvtrRxOnly;
    if (in.elevenRxOnly) return Refusal::ElevenRxOnly;
    if (in.bandReplay) return Refusal::BandReplay;
    if (!in.txEnabled) return Refusal::TxOff;
    if (in.cwDriveZero) return Refusal::CwDriveZero;
    if (in.keyHeld) return Refusal::KeyHeld;
    if (source == Source::Mcp && !in.mcpAllowed) return Refusal::McpNotAllowed;
    return Refusal::None;
}

const char *reasonText(Refusal r)
{
    switch (r) {
    case Refusal::None: return "";
    case Refusal::TxInhibit: return "External TX Inhibit is on";
    case Refusal::Converting: return "a recording is converting to MP4";
    case Refusal::XvtrRxOnly: return "transverter slot is RX-only";
    case Refusal::ElevenRxOnly: return "11 m is receive only";
    case Refusal::BandReplay: return "Transmit is off while the band replays. Click Live first.";
    case Refusal::TxOff: return "the console's TX switch is off";
    case Refusal::CwDriveZero: return "the drive is at 0%, where the radio would still send CW";
    case Refusal::KeyHeld: return "a key or foot switch is still down";
    case Refusal::McpNotAllowed: return "MCP transmit is not allowed";
    }
    return "";
}

const char *operatorText(Refusal r)
{
    switch (r) {
    case Refusal::TxInhibit: return "TX Inhibit is on. Turn it off to transmit.";
    case Refusal::Converting: return "A recording is converting to MP4. Wait for it to finish.";
    case Refusal::XvtrRxOnly: return "This transverter is set to receive only.";
    case Refusal::ElevenRxOnly: return "11 m is receive only.";
    case Refusal::TxOff: return "TX is off. Turn it on to transmit.";
    case Refusal::CwDriveZero: return "Drive is at 0%. Raise it to send CW.";
    case Refusal::KeyHeld: return "A key is held down at the radio. Release it or check its cable.";
    case Refusal::None:
    case Refusal::BandReplay:
    case Refusal::McpNotAllowed: break;
    }
    return "";
}

const char *heldKeyText() { return "Release the key or foot switch, then press it again."; }

const char *sourceName(Source s)
{
    switch (s) {
    case Source::Console: return "console";
    case Source::Mcp: return "MCP";
    case Source::Tci: return "TCI";
    case Source::Cat: return "CAT";
    case Source::SerialPtt: return "serial PTT";
    case Source::FootSwitch: return "foot switch";
    case Source::Vox: return "VOX";
    case Source::VoiceKeyer: return "voice keyer";
    case Source::CwKeyer: return "CW keyer";
    case Source::SerialCwKey: return "serial CW key";
    case Source::WaterfallId: return "waterfall ID";
    }
    return "";
}

}  // namespace lyra::engine::txrules
