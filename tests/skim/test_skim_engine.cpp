// CW Skim — the whole skimmer (ticket 05).  Seam: SkimEngine's public interface
// (IQ in; Skim rows and Skim spots out).  Needs the Deep CW model:
//   test_skim_engine <modelDir> [stem]
#include "dsp/skim/SkimEngine.h"
#include "dsp/skim/SkimWorker.h"
#include "check.h"
#include <map>
#include "synth.h"
#include <chrono>
#include <cmath>
#include <thread>

using lyra::dsp::skim::SkimEngine;
using lyra::dsp::skim::SkimRow;
using lyra::dsp::skim::SkimSpot;

static std::string g_modelDir, g_stem = "deepcw";
constexpr double kRate = 96000, kCentre = 7030000;

static SkimEngine::Options playback() {
    SkimEngine::Options o; o.iqRate = kRate; o.waitWhenBehind = true; o.startMs = 1'000'000; return o;
}

// 30 s of a busy little band: two stations calling CQ.
static std::vector<std::complex<float>> twoStations() {
    auto x = skimtest::makeIq(kRate, 30.0, {}, 0.002, 11);
    skimtest::addMorseIq(x, kRate, 2000.0, "CQ TEST K0EU K0EU CQ TEST K0EU K0EU CQ TEST K0EU", 26, 0.05);
    skimtest::addMorseIq(x, kRate, -3500.0, "CQ N6XG N6XG CQ N6XG N6XG CQ N6XG N6XG CQ N6XG", 24, 0.05, 1.0);
    return x;
}

static void feed(SkimEngine& e, const std::vector<std::complex<float>>& x) {
    for (size_t i = 0; i < x.size(); i += 1024)
        e.process(x.data() + i, int(std::min<size_t>(1024, x.size() - i)));
    e.drain();
}

static const SkimRow* rowNear(const std::vector<SkimRow>& rows, double hz) {
    for (const SkimRow& r : rows) if (std::fabs(r.freqHz - hz) < 40) return &r;
    return nullptr;
}
static const SkimSpot* spotFor(const std::vector<SkimSpot>& spots, const std::string& call) {
    for (const SkimSpot& s : spots) if (s.call == call) return &s;
    return nullptr;
}

TEST(each_station_gets_a_row_with_its_text_and_becomes_a_spot) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    feed(e, twoStations());
    const auto rows = e.rows();
    const SkimRow* a = rowNear(rows, kCentre + 2000);
    const SkimRow* b = rowNear(rows, kCentre - 3500);
    CHECK(a && a->text.find("K0EU") != std::string::npos);
    CHECK(b && b->text.find("N6XG") != std::string::npos);
    if (a) std::printf("    %.1f  %d wpm  \"%s\"\n", a->freqHz, a->wpm, a->text.c_str());
    if (b) std::printf("    %.1f  %d wpm  \"%s\"\n", b->freqHz, b->wpm, b->text.c_str());
    CHECK(a && a->wpm >= 20 && a->wpm <= 32);
    const auto spots = e.spots();
    const SkimSpot* k = spotFor(spots, "K0EU");
    const SkimSpot* n = spotFor(spots, "N6XG");
    CHECK(k && std::fabs(k->freqHz - (kCentre + 2000)) < 40);
    CHECK(n && std::fabs(n->freqHz - (kCentre - 3500)) < 40);
}

TEST(spectrum_reversed_iq_puts_signals_on_the_mirror_side) {
    auto o = playback(); o.spectrumReversed = true;
    SkimEngine e(o);
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    feed(e, twoStations());
    const auto spots = e.spots();
    const SkimSpot* k = spotFor(spots, "K0EU");
    CHECK(k && std::fabs(k->freqHz - (kCentre - 2000)) < 40);
}

TEST(only_signals_inside_the_skim_span_get_rows) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre, kCentre + 40000);   // only the upper half
    feed(e, twoStations());
    CHECK(rowNear(e.rows(), kCentre + 2000) != nullptr);
    CHECK(rowNear(e.rows(), kCentre - 3500) == nullptr);
    CHECK(spotFor(e.spots(), "N6XG") == nullptr);
}

TEST(no_span_means_no_rows) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.clearSpan();
    feed(e, twoStations());
    CHECK(e.rows().empty());
    CHECK(e.spots().empty());
}

TEST(transmitting_stops_new_rows_and_spots) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    e.setTransmitting(true);
    feed(e, twoStations());
    CHECK(e.rows().empty());
    CHECK(e.spots().empty());
    e.setTransmitting(false);
    feed(e, twoStations());
    CHECK(spotFor(e.spots(), "K0EU") != nullptr);
}

TEST(a_known_call_is_spotted_on_one_hearing) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setKnownCall([](const std::string& c) { return c == "W1AW"; });
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    auto x = skimtest::makeIq(kRate, 12.0, {}, 0.002, 5);
    skimtest::addMorseIq(x, kRate, 1500.0, "TU W1AW TEST", 26, 0.05, 1.0);
    feed(e, x);
    CHECK(spotFor(e.spots(), "W1AW") != nullptr);
}

TEST(a_row_goes_away_two_minutes_after_its_signal_stops) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    feed(e, twoStations());
    CHECK(!e.rows().empty());
    const auto quiet = skimtest::makeIq(kRate, 10.0, {}, 0.002, 3);
    for (int i = 0; i < 13; ++i) feed(e, quiet);   // 130 s of noise
    CHECK(e.rows().empty());
    CHECK(spotFor(e.spots(), "K0EU") != nullptr);   // the spot outlives the row
}

// Each row's WPM is the sender's speed (on the air VE3NFN showed 48 when it
// was plainly slower).
TEST(a_rows_wpm_is_the_senders_speed) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    auto x = skimtest::makeIq(kRate, 30.0, {}, 0.002, 17);
    const std::string msg = "CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN K";
    struct Sender { double offsetHz; double wpm; };
    const Sender senders[] = {{-6000.0, 16}, {1500.0, 22}, {8000.0, 30}};
    for (const Sender& s : senders) skimtest::addMorseIq(x, kRate, s.offsetHz, msg, s.wpm, 0.05);
    feed(e, x);
    const auto rows = e.rows();
    for (const Sender& s : senders) {
        const SkimRow* r = rowNear(rows, kCentre + s.offsetHz);
        CHECK(r != nullptr);
        if (!r) continue;
        std::printf("    sent %2.0f WPM -> row says %d\n", s.wpm, r->wpm);
        CHECK(std::abs(r->wpm - int(s.wpm)) <= 3);
    }
}

// When the sender stops to listen, the channel stays open for a while and
// carries only noise; the noise must not set the row's speed.
TEST(a_rows_wpm_holds_when_the_sender_stops_to_listen) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    // About 18 s of CQ, then 17 s of listening (noise only).
    auto x = skimtest::makeIq(kRate, 35.0, {}, 0.002, 23);
    skimtest::addMorseIq(x, kRate, 1500.0, "CQ CQ CQ DE VE3NFN VE3NFN VE3NFN K CQ CQ DE VE3NFN K", 16, 0.02);
    feed(e, x);
    const auto rows = e.rows();
    const SkimRow* r = rowNear(rows, kCentre + 1500);
    CHECK(r != nullptr);
    if (!r) return;
    CHECK(std::abs(r->wpm - 16) <= 3);
}


// A weak signal only part-decoded ("RQ") gives windows that are mostly noise,
// and the keying envelope of noise reads as 40-60 WPM: that number must not
// reach the row.  Unknown (0) is fine; a wrong speed is not.  (On the air
// VE3NFN showed 48 and KM6HBSE 46; the Nov 29 and Dec 5 captures show the same
// on every row holding a letter or two of noise copy.)
TEST(a_weak_rows_wpm_is_the_senders_speed_or_unknown) {
    for (double amp : {0.0001, 0.00007}) {
        SkimEngine e(playback());
        CHECK(e.loadModel(g_modelDir, g_stem));
        e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
        auto x = skimtest::makeIq(kRate, 30.0, {}, 0.002, 31);
        skimtest::addMorseIq(x, kRate, 1500.0, "CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN K", 16, amp);
        feed(e, x);
        const auto rows = e.rows();
        const SkimRow* r = rowNear(rows, kCentre + 1500);
        CHECK(r != nullptr);
        if (!r) continue;
        std::printf("    weak 16 WPM (snr %.0f) -> row says %d  \"%s\"\n", r->snrDb, r->wpm, r->text.c_str());
        CHECK(r->wpm == 0 || std::abs(r->wpm - 16) <= 3);
    }
}

// A weak station Deep CW can still copy must be decoded: on the air on
// 2026-12-05 most 40 m stations sat below the keying gate the main CW
// Decoder uses (p90/p10 >= 9), so CW Skim decoded few of them.
TEST(a_weak_station_is_still_copied) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    auto x = skimtest::makeIq(kRate, 30.0, {}, 0.002, 31);
    skimtest::addMorseIq(x, kRate, 1500.0, "CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN K", 16, 0.0002);
    feed(e, x);
    const auto rows = e.rows();
    const SkimRow* r = rowNear(rows, kCentre + 1500);
    CHECK(r != nullptr);
    if (r) std::printf("    weak 16 WPM (snr %.0f) -> \"%s\"\n", r->snrDb, r->text.c_str());
    CHECK(r && r->text.find("VE3NFN") != std::string::npos);
}

// A carrier drifting across the band (seen on the air 2026-12-05: 7033.5 down
// to 7030.2 kHz in about a minute) looks keyed in each bin it crosses, and
// left about 25 rows holding a letter or nothing.  A row that has copied
// nothing real 20 s after it opened is no signal: it goes, with its channel.
static void addDriftingCarrier(std::vector<std::complex<float>>& x, double fromHz, double toHz, double amp) {
    const double secs = double(x.size()) / kRate;
    double ph = 0;
    for (size_t i = 0; i < x.size(); ++i) {
        const double f = fromHz + (toHz - fromHz) * (double(i) / kRate) / secs;
        ph += 2 * M_PI * f / kRate;
        x[i] += std::polar(float(amp), float(ph));
    }
}

TEST(a_drifting_carrier_leaves_no_rows_behind) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    auto x = skimtest::makeIq(kRate, 60.0, {}, 0.002, 41);
    addDriftingCarrier(x, 3500.0, 200.0, 0.02);
    skimtest::addMorseIq(x, kRate, -5000.0, "CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN K", 18, 0.05);
    feed(e, x);
    int carrierRows = 0;
    for (const SkimRow& r : e.rows()) {
        const double off = r.freqHz - kCentre;
        if (off > 100 && off < 3600 && e.nowMs() - r.firstSeenMs > 25'000) {
            ++carrierRows;
            std::printf("    left over: %.0f  \"%s\"\n", off, r.text.c_str());
        }
    }
    std::printf("    %d old rows on the carrier's path\n", carrierRows);
    CHECK(carrierRows == 0);
    const auto rows = e.rows();
    const SkimRow* real = rowNear(rows, kCentre - 5000);   // the CQ'ing station keeps its row
    if (real) std::printf("    station: \"%s\"\n", real->text.c_str());
    CHECK(real && real->text.find("VE3NFN") != std::string::npos);
}

// A carrier sweeping steadily through the band (on the air 2026-12-05 at
// 05:10 UTC: 7.032 down to 7.030 MHz in a few minutes, about 15 Hz/s; earlier,
// 7033.5 to 7030.2 kHz in a minute) leaves the 50 Hz row match behind and
// opened a fresh row every ~100 Hz: 15-17 rows of a stray letter or two at
// any moment, each living out its 20 s.  A found signal that keeps stepping
// one way is a carrier and opens no row, and no new row opens beside one just
// dropped for copying nothing.  Count every row ever opened on its path.
static int rowsOnSweep(double fromHz, double toHz, double secs, double* stationHz, std::string* stationText) {
    SkimEngine e(playback());
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
    auto x = skimtest::makeIq(kRate, secs, {}, 0.002, 43);
    addDriftingCarrier(x, fromHz, toHz, 0.02);
    skimtest::addMorseIq(x, kRate, -5000.0, "CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN VE3NFN K CQ CQ DE VE3NFN K", 18, 0.05);
    std::map<int, std::pair<double, std::string>> seen;
    const double lo = std::min(fromHz, toHz) - 100, hi = std::max(fromHz, toHz) + 100;
    const size_t step = size_t(kRate);   // look once a second of audio
    for (size_t i = 0; i < x.size(); i += step) {
        const size_t end = std::min(x.size(), i + step);
        for (size_t j = i; j < end; j += 1024) e.process(x.data() + j, int(std::min<size_t>(1024, end - j)));
        e.drain();
        for (const SkimRow& r : e.rows()) {
            const double off = r.freqHz - kCentre;
            if (off > lo && off < hi) seen[r.id] = {off, r.text};
        }
    }
    const auto rows = e.rows();
    const SkimRow* real = rowNear(rows, kCentre - 5000);
    *stationHz = real ? real->freqHz : 0;
    *stationText = real ? real->text : "";
    for (auto& [id, v] : seen) std::printf("      row %d at %+.0f  \"%s\"\n", id, v.first, v.second.c_str());
    return int(seen.size());
}

TEST(a_steadily_sweeping_carrier_opens_almost_no_rows) {
    struct Sweep { double from, to, secs; };
    for (const Sweep s : {Sweep{3500, 200, 60}, Sweep{3500, 1000, 80}, Sweep{3500, 1000, 150}}) {
        double stationHz = 0; std::string station;
        const int n = rowsOnSweep(s.from, s.to, s.secs, &stationHz, &station);
        std::printf("    sweep %.0f -> %.0f Hz in %.0f s: %d rows on its path\n", s.from, s.to, s.secs, n);
        CHECK(n <= 6);   // the first few, before the sweep shows (its steps must be 4 s old)
        CHECK(station.find("VE3NFN") != std::string::npos);   // the CQ'ing station keeps its row
    }
}

// The Live tab's waterfall: its own columns (test_skim_waterfall), numbered
// and kept by the engine.
static void feedBlocks(SkimEngine& e, const std::vector<std::complex<float>>& x, size_t block) {
    for (size_t i = 0; i < x.size(); i += block)
        e.process(x.data() + i, int(std::min(block, x.size() - i)));
}

// The newest column, empty when there is none.
static lyra::dsp::skim::SkimColumn latest(const SkimEngine& e) {
    const auto c = e.columnsAfter(0);
    return c.empty() ? lyra::dsp::skim::SkimColumn{} : c.back();
}
static double peakHz(const lyra::dsp::skim::SkimColumn& c) {
    size_t best = 0;
    for (size_t i = 1; i < c.db.size(); ++i) if (c.db[i] > c.db[best]) best = i;
    return c.lowHz + double(best) * c.binHz;
}

TEST(a_waterfall_column_has_the_signal_at_its_frequency) {
    SkimEngine e(playback());
    e.setColumnsPerSecond(2);
    e.setSpan(kCentre, kCentre - 10000, kCentre + 10000);
    const auto x = skimtest::makeIq(kRate, 2.0, {{2000.0, 0.05, false}}, 0.002, 5);
    feed(e, x);
    const auto c = latest(e);
    CHECK(c.serial > 0);
    CHECK(c.lowHz <= kCentre - 10000 && c.lowHz + c.binHz * double(c.db.size()) >= kCentre + 10000);
    CHECK(c.binHz > 5 && c.binHz < 20);
    CHECK(std::fabs(peakHz(c) - (kCentre + 2000)) < 2 * c.binHz);
    feed(e, x);
    CHECK(latest(e).serial > c.serial);
}

TEST(the_waterfall_column_is_in_rf_order_for_reversed_iq) {
    auto o = playback(); o.spectrumReversed = true;
    SkimEngine e(o);
    e.setColumnsPerSecond(2);
    e.setSpan(kCentre, kCentre - 10000, kCentre + 10000);
    feed(e, skimtest::makeIq(kRate, 2.0, {{2000.0, 0.05, false}}, 0.002, 5));
    const auto c = latest(e);
    CHECK(!c.db.empty() && std::fabs(peakHz(c) - (kCentre - 2000)) < 2 * c.binHz);
}

TEST(no_span_means_no_waterfall_column) {
    SkimEngine e(playback());
    e.setColumnsPerSecond(10);
    feed(e, skimtest::makeIq(kRate, 2.0, {}, 0.002, 5));
    CHECK(latest(e).db.empty());
    CHECK(e.columnSerial() == 0);
}

TEST(no_waterfall_is_worked_out_until_one_is_shown) {
    SkimEngine e(playback());
    e.setSpan(kCentre, kCentre - 1000, kCentre + 1000);
    const auto x = skimtest::makeIq(kRate, 2.0, {}, 0.002, 5);
    feedBlocks(e, x, 1024);
    CHECK(e.columnSerial() == 0);
    e.setColumnsPerSecond(10);
    feedBlocks(e, x, 1024);
    const long long shown = e.columnSerial();
    CHECK(shown >= 17 && shown <= 20);
    e.setColumnsPerSecond(0);
    feedBlocks(e, x, 1024);
    CHECK(e.columnSerial() == shown);
}

TEST(transmitting_makes_no_waterfall_column) {
    SkimEngine e(playback());
    e.setColumnsPerSecond(10);
    e.setSpan(kCentre, kCentre - 1000, kCentre + 1000);
    e.setTransmitting(true);
    feedBlocks(e, skimtest::makeIq(kRate, 2.0, {}, 0.002, 5), 1024);
    CHECK(e.columnSerial() == 0);
}

TEST(a_reader_gets_every_column_once_and_in_order) {
    SkimEngine e(playback());
    e.setColumnsPerSecond(40);
    e.setSpan(kCentre, kCentre - 10000, kCentre + 10000);
    const auto x = skimtest::makeIq(kRate, 5.0, {}, 0.002, 5);
    std::vector<long long> got;
    size_t most = 0;
    // Reads every 100 ms, now and then a second late.
    const size_t step = size_t(kRate / 10);
    for (size_t i = 0, tick = 0; i < x.size(); i += step, ++tick) {
        e.process(x.data() + i, int(std::min(step, x.size() - i)));
        if (tick % 20 > 9 && i + step < x.size()) continue;
        const auto cols = e.columnsAfter(got.empty() ? 0 : got.back());
        most = std::max(most, cols.size());
        for (const auto& c : cols) got.push_back(c.serial);
    }
    CHECK(got.size() >= 194 && got.size() <= 200);
    for (size_t i = 0; i < got.size(); ++i) CHECK(got[i] == (long long)i + 1);
    CHECK(most > 20);
    CHECK(!got.empty() && e.columnsAfter(got.back()).empty());
}

TEST(the_engine_keeps_the_last_120_columns) {
    SkimEngine e(playback());
    e.setColumnsPerSecond(40);
    e.setSpan(kCentre, kCentre - 1000, kCentre + 1000);
    feedBlocks(e, skimtest::makeIq(kRate, 7.0, {}, 0.002, 5), 1024);
    const auto cols = e.columnsAfter(0);
    CHECK(e.columnSerial() > 120);
    CHECK(cols.size() == 120);
    CHECK(!cols.empty() && cols.back().serial == e.columnSerial());
    CHECK(!cols.empty() && cols.front().serial == e.columnSerial() - 119);
}

TEST(the_waterfall_changes_nothing_that_is_found_or_copied) {
    const auto x = twoStations();
    std::vector<SkimRow> rows[2];
    std::vector<SkimSpot> spots[2];
    for (int i = 0; i < 2; ++i) {
        SkimEngine e(playback());
        CHECK(e.loadModel(g_modelDir, g_stem));
        e.setColumnsPerSecond(i ? 60 : 0);
        e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
        feed(e, x);
        rows[i] = e.rows();
        spots[i] = e.spots();
        // Two decoders share the work, and either station can be done first.
        std::sort(spots[i].begin(), spots[i].end(), [](const SkimSpot& a, const SkimSpot& b) { return a.call < b.call; });
    }
    CHECK(!rows[0].empty() && rows[0].size() == rows[1].size());
    for (size_t i = 0; i < std::min(rows[0].size(), rows[1].size()); ++i) {
        CHECK(rows[0][i].freqHz == rows[1][i].freqHz && rows[0][i].snrDb == rows[1][i].snrDb);
        CHECK(rows[0][i].firstSeenMs == rows[1][i].firstSeenMs);
        CHECK(rows[0][i].text == rows[1][i].text);
    }
    CHECK(!spots[0].empty() && spots[0].size() == spots[1].size());
    for (size_t i = 0; i < std::min(spots[0].size(), spots[1].size()); ++i) {
        CHECK(spots[0][i].call == spots[1][i].call && spots[0][i].freqHz == spots[1][i].freqHz);
    }
}

TEST(columns_go_on_while_tuning) {
    SkimEngine e(playback());
    e.setColumnsPerSecond(10);
    const auto x = skimtest::makeIq(kRate, 4.0, {}, 0.002, 5);
    // The span is read every 100 ms, a little on each time.
    const size_t step = size_t(kRate / 10);
    for (size_t i = 0; i + step <= x.size(); i += step) {
        const double centre = kCentre + double(i / step) * 20;
        e.setSpan(centre, centre - 10000, centre + 10000);
        e.process(x.data() + i, int(step));
    }
    CHECK(e.columnSerial() >= 38);
}

// Carrier blocks for the worker whose samples join on only when all arrive.
struct CarrierFeed {
    double phase = 0;
    std::vector<double> iq;
    std::vector<std::complex<float>> noise = skimtest::makeIq(kRate, 1.0, {}, 0.002, 5);
    void feed(lyra::dsp::skim::SkimWorker& w, int n) {
        iq.resize(size_t(n) * 2);
        for (int i = 0; i < n; ++i) {
            const auto g = noise[size_t(i) % noise.size()];
            iq[size_t(2 * i)] = 0.3 * std::cos(phase) + g.real();
            iq[size_t(2 * i + 1)] = 0.3 * std::sin(phase) + g.imag();
            phase = std::fmod(phase + 2 * M_PI * 1003.7 / kRate, 2 * M_PI);
        }
        w.feed(iq.data(), n, int(kRate));
    }
};
// How far the carrier falls in any column.  A join spreads it over the band,
// which lifts what passes for the noise under it.
static float worstFall(const std::vector<lyra::dsp::skim::SkimColumn>& cols) {
    float lo = 999, hi = -999;
    for (const auto& c : cols) {
        const float v = c.db[size_t(std::lround((kCentre + 1003.7 - c.lowHz) / c.binHz))];
        lo = std::min(lo, v); hi = std::max(hi, v);
    }
    return hi - lo;
}
static void startWorker(lyra::dsp::skim::SkimWorker& w) {
    lyra::dsp::skim::SkimWorker::Config c;
    c.modelDir = g_modelDir; c.modelStem = g_stem; c.waitWhenBehind = true;
    w.setConfig(c);
    w.setColumnsPerSecond(40);
    w.setSpan(kCentre, lyra::dsp::skim::Segment{kCentre - 5000, kCentre + 5000});
    w.setEnabled(true);
    CarrierFeed first;
    for (int i = 0; i < 1000 && w.columnSerial() < 1; ++i) {
        first.feed(w, 960);
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
}

TEST(samples_the_worker_had_no_room_for_leave_no_join_in_the_picture) {
    lyra::dsp::skim::SkimWorker w;
    startWorker(w);
    std::this_thread::sleep_for(std::chrono::milliseconds(400));
    long long last = w.columnSerial();
    const long long before = w.droppedSamples();
    CarrierFeed f;
    f.feed(w, 1100000);          // more than the ring holds
    std::vector<lyra::dsp::skim::SkimColumn> got;
    auto read = [&] { for (auto& c : w.columnsAfter(last)) { last = c.serial; got.push_back(std::move(c)); } };
    for (int i = 0; i < 400; ++i) {
        f.feed(w, 9600);
        read();
        std::this_thread::sleep_for(std::chrono::milliseconds(2));
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(300));
    read();
    std::printf("    %lld dropped, %zu columns, the carrier %.1f dB down at worst\n", w.droppedSamples() - before, got.size(), worstFall(got));
    CHECK(w.droppedSamples() > before);
    CHECK(got.size() > 60);
    CHECK(worstFall(got) < 3);
}

TEST(a_stream_that_stalls_leaves_no_join_in_the_picture) {
    lyra::dsp::skim::SkimWorker w;
    startWorker(w);
    std::vector<lyra::dsp::skim::SkimColumn> got;
    long long last = 0;
    for (int i = 0; i < 4; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(800));   // it runs dry
        if (i == 0) last = w.columnSerial();
        for (auto& c : w.columnsAfter(last)) { last = c.serial; got.push_back(std::move(c)); }
        CarrierFeed f;
        f.phase = i * 2.0;
        f.feed(w, 96000);
    }
    std::printf("    %zu columns, the carrier %.1f dB down at worst\n", got.size(), worstFall(got));
    CHECK(got.size() >= 100);
    CHECK(worstFall(got) < 3);
}

// The finder and the decoder get the samples as they always did.
TEST(a_join_changes_nothing_that_is_found_or_copied) {
    const auto x = twoStations();
    std::vector<SkimRow> rows[2];
    for (int k = 0; k < 2; ++k) {
        SkimEngine e(playback());
        CHECK(e.loadModel(g_modelDir, g_stem));
        e.setColumnsPerSecond(10);
        e.setSpan(kCentre, kCentre - 40000, kCentre + 40000);
        for (size_t i = 0; i < x.size(); i += 8192) {
            const int n = int(std::min<size_t>(8192, x.size() - i));
            e.process(x.data() + i, n, k ? std::vector<int>{0, n / 3, n / 2} : std::vector<int>{});
        }
        e.drain();
        rows[k] = e.rows();
    }
    CHECK(!rows[0].empty() && rows[0].size() == rows[1].size());
    for (size_t i = 0; i < std::min(rows[0].size(), rows[1].size()); ++i) {
        CHECK(rows[0][i].freqHz == rows[1][i].freqHz && rows[0][i].snrDb == rows[1][i].snrDb);
        CHECK(rows[0][i].firstSeenMs == rows[1][i].firstSeenMs && rows[0][i].text == rows[1][i].text);
    }
}

// The worker makes a new engine each time CW Skim is switched on.
TEST(column_serials_go_on_over_a_restart) {
    lyra::dsp::skim::SkimWorker w;
    lyra::dsp::skim::SkimWorker::Config c;
    c.modelDir = g_modelDir; c.modelStem = g_stem; c.waitWhenBehind = true;
    w.setConfig(c);
    w.setColumnsPerSecond(40);
    w.setSpan(kCentre, lyra::dsp::skim::Segment{kCentre - 1000, kCentre + 1000});
    const auto x = skimtest::makeIq(kRate, 1.0, {}, 0.002, 5);
    std::vector<double> iq;
    for (auto s : x) { iq.push_back(s.real()); iq.push_back(s.imag()); }
    auto run = [&] {
        w.setEnabled(true);
        const long long before = w.columnSerial();
        for (int i = 0; i < 1000 && w.columnSerial() < before + 5; ++i) {
            w.feed(iq.data(), int(x.size()) / 10, int(kRate));
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
    };
    run();
    const long long first = w.columnSerial();
    CHECK(first >= 5);
    w.setEnabled(false);
    CHECK(w.columnsAfter(0).empty());
    const long long last = w.columnSerial();
    CHECK(last >= first);
    run();
    const auto cols = w.columnsAfter(last);
    CHECK(cols.size() >= 5);
    CHECK(!cols.empty() && cols.front().serial == last + 1);
    w.setEnabled(false);
}

int main(int argc, char** argv) {
    if (argc < 2) { std::printf("usage: test_skim_engine <modelDir> [stem]\n"); return 2; }
    g_modelDir = argv[1];
    if (argc > 2) g_stem = argv[2];
    return runAll();
}
