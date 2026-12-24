// Worked spots (CONTEXT.md, "Console and spots").  SDRLogger+ is the only judge
// of what is worked: it tells Lyra over the Combo link, and SpotStore marks the
// matching spots so the console can dim them.  Seam: SpotStore's public
// interface (addSpot / setWorked / clearWorked / spotsInSpan), with the real
// Prefs on a throwaway QSettings.  No radio.
#include "prefs.h"
#include "spotstore.h"
#include "check.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTemporaryDir>
#include <QVariantMap>

#include "hl2_stream.h"
#include "wdsp_engine.h"
bool lyra::ipc::HL2Stream::txBlocksBandJump(quint32, bool) { return false; }
void lyra::ipc::HL2Stream::setRx1FreqHz(quint32) {}
void lyra::ipc::HL2Stream::setVfoBHz(quint32) {}
void lyra::ipc::HL2Stream::setSplitEnabled(bool) {}
void lyra::ipc::HL2Stream::setRptActive(bool) {}
int lyra::dsp::WdspEngine::cwMarkerOffsetForMode(const QString &) const { return 0; }

using lyra::ui::Prefs;
using lyra::ui::SpotStore;

static const quint32 kGold = 0xFFFFD700u;

// The spot's "worked" flag as the console reads it, or -1 if it is not shown.
static int workedOf(const SpotStore &s, const QString &call, double centreHz) {
    for (const QVariant &v : s.spotsInSpan(centreHz, 400000, false)) {
        const QVariantMap m = v.toMap();
        if (m.value("call").toString() == call) return m.value("worked").toBool() ? 1 : 0;
    }
    return -1;
}

TEST(a_spot_is_not_worked_until_sdrlogger_says_so) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("DL1ABC", "CW", 7010000, kGold, "", "tci");
    CHECK(workedOf(s, "DL1ABC", 7010000) == 0);
    s.setWorked("DL1ABC", 7010000, "", true);
    CHECK(workedOf(s, "DL1ABC", 7010000) == 1);
}

TEST(worked_on_one_band_does_not_dim_the_station_on_another) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("DL1ABC", "CW", 14025000, kGold, "", "spothole");
    s.setWorked("DL1ABC", 7010000, "", true);
    CHECK(workedOf(s, "DL1ABC", 14025000) == 0);
}

TEST(a_spot_that_arrives_after_the_qso_is_logged_is_already_worked) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.setWorked("dl1abc", 7030000, "", true);
    s.addSpot("DL1ABC", "CW", 7012000, kGold, "", "telnet:dxc");
    CHECK(workedOf(s, "DL1ABC", 7012000) == 1);
}

TEST(where_the_contest_counts_modes_apart_only_that_mode_is_worked) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("DL1ABC", "CW", 7010000, kGold, "", "tci");
    s.setWorked("DL1ABC", 7010000, "CW", true);
    CHECK(workedOf(s, "DL1ABC", 7010000) == 1);
    // The same station spotted on phone on the same band is a new QSO.
    s.addSpot("DL1ABC", "LSB", 7150000, kGold, "", "tci");
    CHECK(workedOf(s, "DL1ABC", 7150000) == 0);
    // CWU and CW are the same mode.
    s.addSpot("DL1ABC", "CWU", 7011000, kGold, "", "tci");
    CHECK(workedOf(s, "DL1ABC", 7011000) == 1);
}

TEST(sdrlogger_can_take_worked_back) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("DL1ABC", "CW", 7010000, kGold, "", "tci");
    s.setWorked("DL1ABC", 7010000, "", true);
    s.setWorked("DL1ABC", 7010000, "", false);
    CHECK(workedOf(s, "DL1ABC", 7010000) == 0);
}

TEST(clearing_forgets_every_worked_station) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("DL1ABC", "CW", 7010000, kGold, "", "tci");
    s.setWorked("DL1ABC", 7010000, "", true);
    s.clearWorked();
    CHECK(workedOf(s, "DL1ABC", 7010000) == 0);
}

TEST(marking_a_station_worked_redraws_the_spots) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    int changes = 0;
    QObject::connect(&s, &SpotStore::changed, [&changes] { ++changes; });
    s.setWorked("DL1ABC", 7010000, "", true);
    CHECK(changes == 1);
    s.setWorked("DL1ABC", 7010000, "", true);   // no news: no redraw
    CHECK(changes == 1);
}

// The spot's "need" as the console reads it (0 none, 1 new DXCC, 2 new band), or -1.
static int needOf(const SpotStore &s, const QString &call, double centreHz) {
    for (const QVariant &v : s.spotsInSpan(centreHz, 400000, false)) {
        const QVariantMap m = v.toMap();
        if (m.value("call").toString() == call) return m.value("need").toInt();
    }
    return -1;
}

// Lyra's own logger marks spots with setLogStatus: 1 new DXCC, 2 new band, 3 worked.
TEST(the_logbook_marks_a_spot_new_dxcc_new_band_or_worked) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("JA1ABC", "CW", 14025000, kGold, "", "spothole");
    s.addSpot("DL1ABC", "CW", 14030000, kGold, "", "spothole");
    s.setLogStatus("JA1ABC", 14025000, 1);
    s.setLogStatus("dl1abc", 14000000, 2);
    CHECK(needOf(s, "JA1ABC", 14025000) == 1);
    CHECK(needOf(s, "DL1ABC", 14025000) == 2);
    CHECK(workedOf(s, "JA1ABC", 14025000) == 0);
    s.setLogStatus("JA1ABC", 14025000, 3);
    CHECK(needOf(s, "JA1ABC", 14025000) == 0);
    CHECK(workedOf(s, "JA1ABC", 14025000) == 1);
    s.setLogStatus("JA1ABC", 14025000, 0);
    CHECK(workedOf(s, "JA1ABC", 14025000) == 0);
    // Both lists carry it.
    bool listed = false;
    for (const QVariant &v : s.allSpots()) {
        const QVariantMap m = v.toMap();
        if (m.value("call").toString() == "DL1ABC") listed = m.value("need").toInt() == 2 && !m.value("worked").toBool();
    }
    CHECK(listed);
}

TEST(the_logbooks_marks_are_per_band_and_outlive_the_combo_link) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.setLogStatus("DL1ABC", 7010000, 3);
    s.addSpot("DL1ABC", "CW", 14025000, kGold, "", "tci");
    CHECK(workedOf(s, "DL1ABC", 14025000) == 0);
    s.addSpot("DL1ABC", "CW", 7012000, kGold, "", "tci");
    s.clearWorked();
    CHECK(workedOf(s, "DL1ABC", 7012000) == 1);
}

TEST(a_logbook_mark_that_changes_nothing_does_not_redraw) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    int changes = 0;
    QObject::connect(&s, &SpotStore::changed, [&changes] { ++changes; });
    s.setLogStatus("DL1ABC", 7010000, 1);
    s.setLogStatus("DL1ABC", 7010000, 1);
    s.setLogStatus("DL1ABC", 500000, 1);    // off the bands
    s.setLogStatus("DL2ABC", 7010000, 0);   // nothing there to clear
    s.setLogStatus("DL1ABC", 7010000, 9);   // not a status
    CHECK(changes == 1);
}

TEST(the_whole_list_says_who_spotted_it_and_whether_cw_skim_hears_it) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("DL1ABC", "CW", 14025000, kGold, "up 2  de w3lpl", "telnet", QString(), "w3lpl");
    s.addSpot("JA1XYZ", "CW", 14030000, kGold, "CW Skim 18 dB", "skimmer");
    s.addSpot("DL1ABC", "CW", 14025100, kGold, "CW Skim 20 dB", "skimmer");   // Skim hears a cluster spot
    QVariantMap dl, ja;
    for (const QVariant &v : s.allSpots()) {
        const QVariantMap m = v.toMap();
        if (m.value("call").toString() == "DL1ABC") dl = m;
        if (m.value("call").toString() == "JA1XYZ") ja = m;
    }
    CHECK(dl.value("spotter").toString() == "W3LPL");
    CHECK(dl.value("skimHeard").toBool());
    CHECK(ja.value("spotter").toString().isEmpty());
    CHECK(ja.value("skimHeard").toBool());
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-SpotWorked");
    QCoreApplication::setApplicationName("LyraTest-SpotWorked");
    QTemporaryDir tmp;
    if (!tmp.isValid()) return 2;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    return runAll();
}
