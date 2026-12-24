// Where a click on a spot leaves RX1: the mode, and the dial that puts the
// station on the CW pitch.  Seam: SpotStore::activate with the real Prefs on a
// throwaway QSettings.  No radio: the stream and engine are stand-ins whose
// only working parts are the calls stubbed here, at a 700 Hz pitch.
#include "CwSideband.h"
#include "prefs.h"
#include "spotstore.h"
#include "check.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTemporaryDir>

#include "hl2_stream.h"
#include "wdsp_engine.h"

static qint64 gDial = 0;
bool lyra::ipc::HL2Stream::txBlocksBandJump(quint32, bool) { return false; }
void lyra::ipc::HL2Stream::setRx1FreqHz(quint32 hz) { gDial = hz; }
void lyra::ipc::HL2Stream::setVfoBHz(quint32) {}
void lyra::ipc::HL2Stream::setSplitEnabled(bool) {}
void lyra::ipc::HL2Stream::setRptActive(bool) {}
int lyra::dsp::WdspEngine::cwMarkerOffsetForMode(const QString &m) const {
    return m == QLatin1String("CWU") ? 700 : m == QLatin1String("CWL") ? -700 : 0;
}

using lyra::ui::Prefs;
using lyra::ui::SpotStore;

// The TCI server's own mode reading, cut from src/tci_server.cpp by CMake.
struct TciServer { QString fromTciMode(const QString &tciMode, const QString &inUse) const; };
using lyra::ui::cwModeFrom;
#include "mode_from_tci_server.inc"

// Never constructed: the stubs above touch no member.
alignas(lyra::ipc::HL2Stream) static char gStreamRoom[sizeof(lyra::ipc::HL2Stream)];
alignas(lyra::dsp::WdspEngine) static char gEngineRoom[sizeof(lyra::dsp::WdspEngine)];

struct Click { QString mode; qint64 carrier; qint64 dial; };

// Clicks a spot of `spotMode` at `hz` while RX1 is in `from`.
static Click click(const QString &from, const QString &spotMode, qint64 hz) {
    Prefs p;
    SpotStore s(&p, reinterpret_cast<lyra::ipc::HL2Stream *>(gStreamRoom),
                reinterpret_cast<lyra::dsp::WdspEngine *>(gEngineRoom));
    p.setMode(from);
    s.addSpot("N5EE", spotMode, hz, 0, "", "telnet");
    gDial = 0;
    s.activate("N5EE");
    const QString m = p.mode();
    const int off = m == QLatin1String("CWU") ? 700 : m == QLatin1String("CWL") ? -700 : 0;
    return {m, gDial + off, gDial};
}

static const qint64 kBands[] = {1820000, 3530000, 7030000, 10110000, 14030000, 28030000};

TEST(a_cw_spot_keeps_the_sideband_in_use_and_lands_on_its_frequency) {
    for (const char *from : {"CWU", "CWL"})
        for (const char *spot : {"CW", "cw", "CWU", "CWL"})
            for (const qint64 hz : kBands) {
                const Click c = click(from, spot, hz);
                CHECK(c.mode == QLatin1String(from));
                CHECK(c.carrier == hz);
            }
}

TEST(a_cw_spot_from_another_mode_uses_cwu_on_every_band) {
    for (const char *from : {"USB", "LSB", "AM", "DIGU"})
        for (const char *spot : {"CW", "CWL"})
            for (const qint64 hz : kBands) {
                const Click c = click(from, spot, hz);
                CHECK(c.mode == QStringLiteral("CWU"));
                CHECK(c.dial == hz - 700);
            }
}

TEST(phone_digital_and_am_spots_are_as_they_were) {
    CHECK(click("CWU", "SSB", 7200000).mode == QStringLiteral("LSB"));
    CHECK(click("CWU", "SSB", 14200000).mode == QStringLiteral("USB"));
    CHECK(click("CWU", "SSB", 14200000).dial == 14200000);
    CHECK(click("USB", "LSB", 14200000).mode == QStringLiteral("LSB"));
    CHECK(click("CWL", "FT8", 7074000).mode == QStringLiteral("DIGU"));
    CHECK(click("CWL", "FT8", 7074000).dial == 7074000);
    CHECK(click("USB", "RTTY", 14080000).mode == QStringLiteral("DIGU"));
    CHECK(click("USB", "AM", 3885000).mode == QStringLiteral("AM"));
    CHECK(click("USB", "AM", 3885000).dial == 3885000);
}

// As the logbook's own rigMode has them.
TEST(every_digital_mode_a_cluster_names_is_tuned_in_digu) {
    for (const char *spot : {"JS8", "JT65", "JT9", "MSK144", "Q65", "FST4", "OLIVIA", "SSTV", "PSK31", "js8"})
        for (const char *from : {"CWU", "CWL", "USB"}) {
            const Click c = click(from, spot, 14078000);
            CHECK(c.mode == QStringLiteral("DIGU") && c.dial == 14078000);
        }
    CHECK(click("CWU", "DIGL", 14078000).mode == QStringLiteral("DIGL"));
    CHECK(click("CWU", "RTTY-R", 14078000).mode == QStringLiteral("DIGL"));
}

TEST(a_spot_that_names_no_mode_leaves_the_mode_alone) {
    for (const char *from : {"CWU", "CWL", "USB", "DIGU"}) {
        CHECK(click(from, "", 7030000).mode == QLatin1String(from));
        CHECK(click(from, "THOR", 7030000).mode == QLatin1String(from));
    }
    CHECK(click("USB", "", 7030000).dial == 7030000);
}

// The mode stays, so the dial is a pitch off the spot in CW as for a CW spot.
TEST(a_spot_that_names_no_mode_is_heard_on_the_pitch_in_cw) {
    for (const char *spot : {"", "THOR"})
        for (const qint64 hz : kBands) {
            CHECK(click("CWU", spot, hz).dial == hz - 700);
            CHECK(click("CWL", spot, hz).dial == hz + 700);
            CHECK(click("DIGU", spot, hz).dial == hz);
        }
}

// A TCI program that says only "CW": the sideband in use stays, as for a spot.
TEST(cw_from_a_tci_program_keeps_the_sideband_in_use) {
    const TciServer tci;
    for (const char *cw : {"CW", "cw"}) {
        CHECK(tci.fromTciMode(cw, "CWU") == QStringLiteral("CWU"));
        CHECK(tci.fromTciMode(cw, "CWL") == QStringLiteral("CWL"));
        for (const char *from : {"USB", "LSB", "DIGU", ""}) CHECK(tci.fromTciMode(cw, from) == QStringLiteral("CWU"));
    }
    CHECK(tci.fromTciMode("CWL", "CWU") == QStringLiteral("CWL"));   // one that names the sideband gets it
    CHECK(tci.fromTciMode("CWU", "CWL") == QStringLiteral("CWU"));
    CHECK(tci.fromTciMode("NFM", "CWU") == QStringLiteral("FM"));
    CHECK(tci.fromTciMode("THOR", "CWU").isEmpty());
}

// The calls the display draws, in the order of their frequencies.
static QStringList drawn(const SpotStore &s) {
    QStringList out;
    for (const QVariant &v : s.spotsInSpan(14050000, 100000)) out << v.toMap().value("call").toString();
    return out;
}

TEST(rbn_takes_the_display_and_leaves_the_bank_alone) {
    Prefs p;
    SpotStore s(&p, reinterpret_cast<lyra::ipc::HL2Stream *>(gStreamRoom),
                reinterpret_cast<lyra::dsp::WdspEngine *>(gEngineRoom));
    p.setMode("CWU");
    s.addSpot("K1ABC", "CW", 14020000, 0, "", "telnet");
    s.addSpot("N5EE", "CW", 14030000, 0, "UP 2", "spothole");
    CHECK(drawn(s) == QStringList({"K1ABC", "N5EE"}));

    s.showRbn(true, {{"N5EE", 14031000, "20 dB", "W3LPL-#", 5}, {"DL1AA", 14040000, "9 dB", "DK9IP-#", 6}});
    CHECK(drawn(s) == QStringList({"N5EE", "DL1AA"}));
    CHECK(s.allSpots().size() == 2);          // the logbook, MCP and TCI still read the feeds' own
    s.addSpot("W7JET", "CW", 14045000, 0, "", "telnet");
    CHECK(s.allSpots().size() == 3);          // and they still arrive
    CHECK(drawn(s) == QStringList({"N5EE", "DL1AA"}));

    // A click goes where the label is, and to the feed's spot when RBN has none.
    s.activate("N5EE");
    CHECK(p.mode() == QStringLiteral("CWU") && gDial == 14031000 - 700);
    s.activate("DL1AA");
    CHECK(gDial == 14040000 - 700);
    s.activate("K1ABC");
    CHECK(gDial == 14020000 - 700);

    // The log's marks reach RBN's spots.
    s.setLogStatus("DL1AA", 14040000, 3);
    CHECK(s.spotsInSpan(14050000, 100000).last().toMap().value("worked").toBool());

    s.showRbn(true, {});
    CHECK(drawn(s).isEmpty());                // none heard is none shown, not the feeds' again
    s.showRbn(false);
    CHECK(drawn(s) == QStringList({"K1ABC", "N5EE", "W7JET"}));
}

// What MCP's tune_to_spot does: it checks the bank's spot and goes to that one.
TEST(the_banks_own_spot_is_tuned_whatever_rbn_shows) {
    Prefs p;
    SpotStore s(&p, reinterpret_cast<lyra::ipc::HL2Stream *>(gStreamRoom),
                reinterpret_cast<lyra::dsp::WdspEngine *>(gEngineRoom));
    p.setMode("CWU");
    s.addSpot("N5EE", "CW", 14030000, 0, "", "telnet");
    s.addSpot("K1ABC", "CW", 14020000, 0, "", "telnet");
    s.addSpot("K1ABC", "CW", 14020300, 0, "", "skimmer");
    s.showRbn(true, {{"N5EE", 7031000, "", "W3LPL-#", 5}, {"DL1AA", 14040000, "", "DK9IP-#", 6}});
    const auto tuneHz = [&s](const QString &call) {
        for (const QVariant &v : s.allSpots())
            if (v.toMap().value("call").toString() == call) return qint64(v.toMap().value("tuneHz").toDouble());
        return qint64(-1);
    };
    s.activateOwn("n5ee");
    CHECK(tuneHz("N5EE") == 14030000 && gDial == 14030000 - 700);
    s.activateOwn("K1ABC");
    CHECK(tuneHz("K1ABC") == 14020300 && gDial == 14020300 - 700);
    gDial = 0;
    s.activateOwn("DL1AA");
    CHECK(gDial == 0);   // only RBN has it
}

TEST(what_cw_skim_hears_here_shows_beside_rbn) {
    Prefs p;
    SpotStore s(&p, nullptr, reinterpret_cast<lyra::dsp::WdspEngine *>(gEngineRoom));
    s.addSpot("K1ABC", "CW", 14020000, 0, "", "skimmer");
    s.addSpot("N5EE", "CW", 14030000, 0, "", "telnet");
    s.addSpot("N5EE", "CW", 14030200, 0, "", "skimmer");
    s.showRbn(true, {{"N5EE", 14030100, "", "W3LPL-#", 5}});
    CHECK(drawn(s) == QStringList({"K1ABC", "N5EE"}));   // each once
    const QVariantMap heard = s.spotsInSpan(14050000, 100000).last().toMap();
    CHECK(heard.value("color") == s.spotsInSpan(14020000, 100).first().toMap().value("color"));
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-SpotTune");
    QCoreApplication::setApplicationName("LyraTest-SpotTune");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    return runAll();
}
