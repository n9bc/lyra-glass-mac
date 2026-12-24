// CW Skim — Skim spot colour and click (ticket 06).  Seam: SpotStore's public
// interface (addSpot / endSkim / spotsInSpan / activate / the Skim colour
// setting), with the real Prefs on a throwaway QSettings.  No radio: the
// stream and engine are null, so a click shows as the mode set on Prefs and
// the spotActivated echo.
#include "prefs.h"
#include "spotstore.h"
#include "check.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTemporaryDir>
#include <QVariantMap>

// SpotStore calls these only through a non-null stream / engine, which this
// test never gives it; they exist so it links without the radio.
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

static const QString kCyan = QStringLiteral("#ff00e5ff");
static const quint32 kClusterArgb = 0xFFFFD700u;   // gold
static const QString kGold = QStringLiteral("#ffffd700");

static QString colourOf(const SpotStore &s, const QString &call) {
    for (const QVariant &v : s.spotsInSpan(7030000, 200000)) {
        const QVariantMap m = v.toMap();
        if (m.value("call").toString() == call) return m.value("color").toString();
    }
    return {};
}

TEST(a_skim_spot_is_drawn_in_the_skim_colour_cyan_by_default) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    CHECK(s.skimColor().toLower() == QStringLiteral("#00e5ff"));
    s.addSpot("K0EU", "CW", 7009600, 0, "CW Skim", "skimmer");
    CHECK(colourOf(s, "K0EU") == kCyan);
}

TEST(a_cluster_spot_for_a_call_skim_still_hears_keeps_the_skim_colour) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("K0EU", "CW", 7009600, 0, "CW Skim", "skimmer");
    s.addSpot("K0EU", "CW", 7009610, kClusterArgb, "cq", "spothole");
    CHECK(colourOf(s, "K0EU") == kCyan);
    // ...and the other way round: Skim hears a call the cluster already spotted.
    s.addSpot("N6XG", "CW", 7007650, kClusterArgb, "cq", "spothole");
    CHECK(colourOf(s, "N6XG") == kGold);
    s.addSpot("N6XG", "CW", 7007650, 0, "CW Skim", "skimmer");
    CHECK(colourOf(s, "N6XG") == kCyan);
}

TEST(when_skim_stops_hearing_a_call_its_cluster_colour_returns) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("K0EU", "CW", 7009600, kClusterArgb, "cq", "spothole");
    s.addSpot("K0EU", "CW", 7009600, 0, "CW Skim", "skimmer");
    s.endSkim("K0EU");
    CHECK(colourOf(s, "K0EU") == kGold);
}

TEST(when_skim_stops_hearing_a_call_only_it_spotted_the_spot_goes) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    s.addSpot("K0EU", "CW", 7009600, 0, "CW Skim", "skimmer");
    s.endSkim("K0EU");
    CHECK(!s.isSpotted("K0EU"));
}

TEST(the_skim_colour_is_a_saved_setting) {
    Prefs p;
    {
        SpotStore s(&p, nullptr, nullptr);
        s.setSkimColor("#ff8800");
        s.addSpot("K0EU", "CW", 7009600, 0, "CW Skim", "skimmer");
        CHECK(colourOf(s, "K0EU") == QStringLiteral("#ffff8800"));
    }
    SpotStore again(&p, nullptr, nullptr);
    CHECK(again.skimColor().toLower() == QStringLiteral("#ff8800"));
    again.setSkimColor("#00e5ff");
}

static qint64 clickFreq(SpotStore &s, const QString &call) {
    qint64 hz = 0;
    auto c = QObject::connect(&s, &SpotStore::spotActivated,
                              [&](const QString &, const QString &, qint64 f, quint32) { hz = f; });
    s.activate(call);
    QObject::disconnect(c);
    return hz;
}

TEST(clicking_a_skim_spot_in_usb_tunes_there_in_cwu) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    p.setMode("USB");
    s.addSpot("N6XG", "CW", 7007650, 0, "CW Skim", "skimmer");
    CHECK(clickFreq(s, "N6XG") == 7007650);
    CHECK(p.mode() == QStringLiteral("CWU"));
}

TEST(clicking_a_skim_spot_in_cwl_keeps_cwl) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    p.setMode("CWL");
    s.addSpot("N6XG", "CW", 7007650, 0, "CW Skim", "skimmer");
    CHECK(clickFreq(s, "N6XG") == 7007650);
    CHECK(p.mode() == QStringLiteral("CWL"));
}

TEST(clicking_a_call_skim_hears_goes_to_where_skim_hears_it) {
    Prefs p; SpotStore s(&p, nullptr, nullptr);
    p.setMode("LSB");
    s.addSpot("N6XG", "CW", 7008000, kClusterArgb, "cq", "spothole");
    s.addSpot("N6XG", "CW", 7007650, 0, "CW Skim", "skimmer");
    CHECK(clickFreq(s, "N6XG") == 7007650);
    CHECK(p.mode() == QStringLiteral("CWU"));
}

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName("LyraTest-SkimColour");
    QCoreApplication::setApplicationName("LyraTest-SkimColour");
    QTemporaryDir tmp;
    if (!tmp.isValid()) { std::printf("no temp dir\n"); return 2; }
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    return runAll();
}
