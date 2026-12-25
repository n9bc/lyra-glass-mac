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
        in.xvtrShift = true;
        check("a shift to another transverter refuses every source", allRefused(in, Refusal::XvtrShift));
        in.xvtrOutside = true;
        check("VFO A on a transverter without transmit refuses every source",
              allRefused(in, Refusal::XvtrOutside));
        in.elevenRxOnly = in.bandReplay = in.cwFilter = in.keyHeld = true;
        in.txEnabled = false;
        check("... ahead of 11 m, a replay, TX off, the filter and a held key",
              allRefused(in, Refusal::XvtrOutside));
        in.xvtrRxOnly = true;
        check("... after receive only", allRefused(in, Refusal::XvtrRxOnly));
        in.convertLockout = true;
        check("... and after a convert", allRefused(in, Refusal::Converting));
    }
    {
        const XvtrEnd none, two{0, 116e6, true, false}, seventy{1, 404e6, false, false},
            same{2, 116e6, true, false}, deaf{3, 116e6, true, true};
        const auto why = [](const XvtrEnd &a, const XvtrEnd &tx, bool shift) {
            return xvtrTx(a, tx, tx, false, shift).why;
        };
        check("no transverter: nothing to say", xvtrTx(none, none, none, true, true) == XvtrTx{});
        check("one transverter: its PA setting", xvtrTx(two, two, two, false, true) == XvtrTx{Refusal::None, true}
                                                     && xvtrTx(seventy, seventy, seventy, true, false) == XvtrTx{});
        check("transmit on none is refused", why(two, none, false) == Refusal::XvtrOutside
                                                 && why(seventy, none, true) == Refusal::XvtrOutside);
        check("transmit on another: allowed, PA off if either says so",
              xvtrTx(two, seventy, seventy, false, false) == XvtrTx{Refusal::None, true}
                  && xvtrTx(seventy, two, two, false, false) == XvtrTx{Refusal::None, true});
        check("... but not by a shift", why(two, seventy, true) == Refusal::XvtrShift);
        check("... unless both are set the same", why(two, same, true) == Refusal::None);
        const XvtrEnd offset{4, 117e6, true, false}, pa{5, 116e6, false, false};
        check("... in offset and PA", why(two, offset, true) == Refusal::XvtrShift
                                          && why(two, pa, true) == Refusal::XvtrShift);
        check("receive only on either refuses", why(deaf, two, false) == Refusal::XvtrRxOnly
                                                    && why(two, deaf, false) == Refusal::XvtrRxOnly
                                                    && why(deaf, none, false) == Refusal::XvtrRxOnly
                                                    && why(none, deaf, false) == Refusal::XvtrRxOnly);
        check("from HF into one: its PA setting", xvtrTx(none, two, two, false, false) == XvtrTx{Refusal::None, true});
        check("in CW it is what is sent that counts",
              xvtrTx(two, two, none, false, false).why == Refusal::XvtrOutside
                  && xvtrTx(two, none, two, false, false).why == Refusal::None);
        check("for Tune the dial and the oscillator both",
              xvtrTx(two, two, none, true, false).why == Refusal::XvtrOutside
                  && xvtrTx(two, none, two, true, false).why == Refusal::XvtrOutside);
        check("a transverter's PA setting counts wherever it is touched",
              xvtrTx(none, two, none, false, false).paOff && xvtrTx(none, none, two, false, false).paOff);
        const XvtrTx fine{}, off{Refusal::None, true}, bad{Refusal::XvtrOutside, false};
        check("transmitting: no change to where it isn't allowed, or that gives the PA back",
              xvtrChangeRefused(true, fine, bad) && xvtrChangeRefused(true, off, bad)
                  && xvtrChangeRefused(true, off, fine) && xvtrChangeRefused(true, bad, fine));
        check("... but any other", !xvtrChangeRefused(true, fine, fine) && !xvtrChangeRefused(true, off, off)
                                       && !xvtrChangeRefused(true, fine, off));
        check("receiving: any", !xvtrChangeRefused(false, fine, bad) && !xvtrChangeRefused(false, off, fine));
        check("operator: stopped", !std::strcmp(xvtrStoppedText(),
              "Transmit stopped. That change affects a transverter, so make it on receive."));
        check("operator: outside", !std::strcmp(operatorText(Refusal::XvtrOutside),
              "VFO A is on a transverter band but transmit isn't. Turn off split or XIT, or move VFO A."));
        check("operator: shift", !std::strcmp(operatorText(Refusal::XvtrShift),
              "The repeater shift lands on a different transverter. Change the shift."));
        check("operator: receive only", !std::strcmp(operatorText(Refusal::XvtrRxOnly),
              "This transverter is set to receive only."));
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
        in.cwFilter = true;
        check("CW through the wrong filter is refused from every source",
              allRefused(in, Refusal::CwFilter));
        in.cwXit = true;
        check("... because of XIT", allRefused(in, Refusal::CwXit));
        in.cwFilter = false;
        check("XIT alone refuses nothing", keyDownGate(Source::CwKeyer, in) == Refusal::None);
        in.cwFilter = true;
        in.cwXit = false;
        in.keyHeld = true;
        check("the filter is reported ahead of the held key", allRefused(in, Refusal::CwFilter));
        in.txEnabled = false;
        check("TX off is reported ahead of the filter", allRefused(in, Refusal::TxOff));
    }
    {
        // N2ADR: the rows of 40 m, 20 m and 30 m.  Pin 7 is on in receive only.
        const int rx40 = 0x44, tx40 = 0x04, tx20 = 0x08, tx30 = 0x08;
        check("CW, 40 m and 20 m: another filter", cwNeedsOtherFilter(tx40, tx20)
                                                       && cwNeedsOtherFilter(tx20, tx40));
        check("CW, 30 m and 20 m: the same filter", !cwNeedsOtherFilter(tx30, tx20));
        check("CW, outputs off: no filter", !cwNeedsOtherFilter(0, 0));

        const FilterPins now{rx40, tx40};
        check("receiving: any change of the filters",
              !filterChangeRefused(false, now, {0x48, tx20}) && !filterChangeRefused(false, now, now));
        check("transmitting: none that moves either row",
              filterChangeRefused(true, now, {0x48, tx20}) && filterChangeRefused(true, now, {0x48, tx40})
                  && filterChangeRefused(true, now, {rx40, tx20}));
        check("transmitting: one that keeps the pins", !filterChangeRefused(true, now, now));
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
        in.cwDriveZero = in.cwFilter = in.cwXit = in.keyHeld = true;
        check("CW at 0% drive refuses every source, ahead of the filter and a held key",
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
    check("operator: CW split across filters",
          says(Refusal::CwFilter, "CW split needs both VFOs on the same filter. "
                                  "Turn split off, or move VFO A to the transmit band."));
    check("operator: CW, XIT on another filter",
          says(Refusal::CwXit, "XIT puts transmit on another filter. Turn XIT off, or make it smaller."));
    check("operator: the held key itself",
          !std::strcmp(heldKeyText(), "Release the key or foot switch, then press it again."));
    check("operator: a change refused while transmitting",
          !std::strcmp(changeRefusedText(), "Stop transmitting first. That change would switch the filters."));
    check("operator: xvtr",
          says(Refusal::XvtrRxOnly, "This transverter is set to receive only."));
    check("operator: 11 m", says(Refusal::ElevenRxOnly, "11 m is receive only."));
    check("operator: convert",
          says(Refusal::Converting, "A recording is converting to MP4. Wait for it to finish."));
    check("operator: said elsewhere",
          says(Refusal::None, "") && says(Refusal::BandReplay, "") && says(Refusal::McpNotAllowed, ""));
    check("reason: key held", !std::strcmp(reasonText(Refusal::KeyHeld),
                                           "a key or foot switch is still down"));
    check("reason: CW filter", !std::strcmp(reasonText(Refusal::CwFilter),
                                            "VFO A is on another filter than the transmit frequency"));
    check("source name: TCI", !std::strcmp(sourceName(Source::Tci), "TCI"));
    check("source name: serial CW key",
          !std::strcmp(sourceName(Source::SerialCwKey), "serial CW key"));

    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK", g_failures,
                g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
