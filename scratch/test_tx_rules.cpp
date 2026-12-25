// Offline test for the key-down gate (src/engine/TxRules.h): which sources may
// key the radio, and why not.  Pure: no radio, no Qt objects.
//   build: cmake --build build --target test_tx_rules
//   run:   build/test_tx_rules   (or ctest -R '^tx_rules$')
#include "engine/TxRules.h"

#include <cstdio>
#include <cstring>

using namespace lyra::engine::txrules;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-62s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

static const Source kAll[] = {
    Source::Console, Source::Mcp, Source::Tci, Source::Cat, Source::SerialPtt,
    Source::FootSwitch, Source::Vox, Source::VoiceKeyer, Source::CwKeyer,
    Source::SerialCwKey, Source::WaterfallId,
};

// Everything clear: the TX switch on, nothing locked out, MCP allowed.
static GateInput clear()
{
    GateInput in;
    in.txEnabled = true;
    in.mcpAllowed = true;
    return in;
}

static bool allRefused(const GateInput &in, Refusal want)
{
    for (Source s : kAll)
        if (keyDownGate(s, in) != want) return false;
    return true;
}

int main()
{
    std::printf("test_tx_rules\n");

    check("all clear: every source may key", allRefused(clear(), Refusal::None));

    {
        GateInput in = clear();
        in.txInhibit = true;
        check("TX inhibit refuses every source, the foot switch too",
              allRefused(in, Refusal::TxInhibit));
    }

    {
        GateInput in = clear();
        in.bandReplay = true;
        check("a band replay refuses every source, the foot switch too",
              allRefused(in, Refusal::BandReplay));
        check("reason: band replay",
              !std::strcmp(reasonText(Refusal::BandReplay),
                           "Transmit is off while the band replays. Click Live first."));
    }

    {
        GateInput in = clear();
        in.convertLockout = true;
        check("an MP4 convert refuses every source",
              allRefused(in, Refusal::Converting));
    }
    {
        GateInput in = clear();
        in.xvtrRxOnly = true;
        check("an RX-only transverter slot refuses every source",
              allRefused(in, Refusal::XvtrRxOnly));
    }
    {
        GateInput in = clear();
        in.elevenRxOnly = true;
        check("receive-only 11 m refuses every source, the foot switch too",
              allRefused(in, Refusal::ElevenRxOnly));
    }

    {
        GateInput in = clear();
        in.txEnabled = false;
        check("TX switch off refuses every source, the foot switch too",
              allRefused(in, Refusal::TxOff));
    }
    {
        GateInput in = clear();
        in.keyHeld = true;
        check("a key held down at the radio refuses every source, the foot switch too",
              allRefused(in, Refusal::KeyHeld));
        in.txEnabled = false;
        check("TX off is reported ahead of the held key", allRefused(in, Refusal::TxOff));
    }
    {
        GateInput in = clear();
        in.mcpAllowed = false;
        bool ok = keyDownGate(Source::Mcp, in) == Refusal::McpNotAllowed;
        for (Source s : kAll)
            if (s != Source::Mcp && keyDownGate(s, in) != Refusal::None) ok = false;
        check("Allow transmit off refuses MCP only", ok);
    }
    {
        // The operator's hard locks name themselves first, so the reason shown
        // is the one the operator must clear before anything can key.
        GateInput in;   // TX switch off, MCP not allowed
        in.txInhibit = true;
        check("inhibit is reported ahead of TX off and Allow transmit",
              keyDownGate(Source::Mcp, in) == Refusal::TxInhibit);
        in.txInhibit = false;
        check("TX off is reported ahead of Allow transmit",
              keyDownGate(Source::Mcp, in) == Refusal::TxOff);
    }

    // A voice clip whose file was slow to open must not key: a macOS permission
    // prompt can hold the open until someone answers it, hours after the click.
    check("clip loaded at once keys", clipStillWanted(40));
    check("clip loaded within 2 s keys", clipStillWanted(2000));
    check("clip loaded later than that does not", !clipStillWanted(2001));
    check("clip released hours later does not", !clipStillWanted(8LL * 3600 * 1000));

    // The engine's safety log has said these since #94 / #201; keep them.
    check("reason: inhibit", !std::strcmp(reasonText(Refusal::TxInhibit),
                                          "External TX Inhibit is on"));
    check("reason: convert", !std::strcmp(reasonText(Refusal::Converting),
                                          "a recording is converting to MP4"));
    check("reason: xvtr", !std::strcmp(reasonText(Refusal::XvtrRxOnly),
                                       "transverter slot is RX-only"));
    check("reason: TX off", !std::strcmp(reasonText(Refusal::TxOff),
                                         "the console's TX switch is off"));
    check("reason: MCP", !std::strcmp(reasonText(Refusal::McpNotAllowed),
                                      "MCP transmit is not allowed"));
    // What the operator reads: .scratch/tx-safety/spec.md, "Messages".
    const auto says = [](Refusal r, const char *want) { return !std::strcmp(operatorText(r), want); };
    {
        GateInput in = clear();
        in.cwDriveZero = in.keyHeld = true;
        check("CW at 0% drive refuses every source, ahead of a held key",
              allRefused(in, Refusal::CwDriveZero));
        in.txEnabled = false;
        check("TX off is reported ahead of 0% drive", allRefused(in, Refusal::TxOff));
        in.txInhibit = true;
        check("so is TX Inhibit", allRefused(in, Refusal::TxInhibit));
        check("reason and operator text: 0% drive",
              *reasonText(Refusal::CwDriveZero)
                  && !std::strcmp(operatorText(Refusal::CwDriveZero), "Drive is at 0%. Raise it to send CW."));
    }
    check("operator: TX off", says(Refusal::TxOff, "TX is off. Turn it on to transmit."));
    check("operator: inhibit",
          says(Refusal::TxInhibit, "TX Inhibit is on. Turn it off to transmit."));
    check("operator: key held",
          says(Refusal::KeyHeld, "A key is held down at the radio. Release it or check its cable."));
    check("operator: the held key itself",
          !std::strcmp(heldKeyText(), "Release the key or foot switch, then press it again."));
    check("operator: xvtr",
          says(Refusal::XvtrRxOnly, "This transverter is set to receive only."));
    check("operator: 11 m", says(Refusal::ElevenRxOnly, "11 m is receive only."));
    check("operator: convert",
          says(Refusal::Converting, "A recording is converting to MP4. Wait for it to finish."));
    check("operator: said elsewhere",
          says(Refusal::None, "") && says(Refusal::BandReplay, "") && says(Refusal::McpNotAllowed, ""));
    check("reason: key held", !std::strcmp(reasonText(Refusal::KeyHeld),
                                           "a key or foot switch is still down"));
    check("source name: TCI", !std::strcmp(sourceName(Source::Tci), "TCI"));
    check("source name: serial CW key",
          !std::strcmp(sourceName(Source::SerialCwKey), "serial CW key"));

    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK", g_failures,
                g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
