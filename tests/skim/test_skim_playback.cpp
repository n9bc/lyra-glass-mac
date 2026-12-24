// CW Skim — end to end on a real capture (ticket 05).  Seam: SkimEngine fed
// from an IQ WAV, faster than real time (playback mode: nothing skipped).
//   test_skim_playback <modelDir> <stem> <capture.wav> [seconds=60] [dxcc_prefix.csv]
// The Nov 29 40 m capture (CQ WW CW, very busy) must give at least 30 Skim
// spots in its first minute, including K0EU and N6XG.  With Lyra's DXCC
// prefix table given, the spot rule drops calls with no real prefix, as the
// app does (engine/SkimDxcc), and none of the spots lacks one.  Past the
// capture's end it loops, as the app's IQ playback does (LYRA_IQ_LOOP).
#include "dsp/skim/SkimEngine.h"
#include "dsp/skim/SkimSpan.h"
#include "recorder/IqTap.h"
#include "check.h"
#include <algorithm>
#include <chrono>
#include <fstream>
#include <set>
#include <thread>

using namespace lyra::dsp::skim;

static std::string g_modelDir, g_stem, g_wav;
static double g_seconds = 60;
static std::set<std::string> g_prefixes, g_exact;   // from data/dxcc_prefix.csv

// DxccLookup's longest-prefix match (6 characters at most), without Qt.
static bool hasDxccPrefix(const std::string& c) {
    if (g_exact.count(c)) return true;
    for (size_t n = std::min<size_t>(c.size(), 6); n >= 1; --n)
        if (g_prefixes.count(c.substr(0, n))) return true;
    return false;
}
static bool loadPrefixes(const std::string& path) {
    std::ifstream in(path);
    std::string line;
    while (std::getline(in, line)) {
        const size_t comma = line.find(',');
        if (comma == std::string::npos || comma == 0) continue;
        const std::string key = line.substr(0, comma);
        if (key[0] == '=') g_exact.insert(key.substr(1)); else g_prefixes.insert(key);
    }
    return !g_prefixes.empty();
}

TEST(the_nov_29_capture_gives_skim_spots_in_its_first_minute) {
    lyra::recorder::IqWavReader wav;
    std::string err;
    CHECK(wav.open(g_wav, &err));
    if (!wav.isOpen()) { std::printf("    %s\n", err.c_str()); return; }
    const double rate = wav.sampleRate();
    const double centre = double(lyra::recorder::iqFileCenterHz(g_wav));
    const auto span = skimSpan(centre, rate, {{7000000, 7125000}});
    CHECK(span.has_value());
    if (!span) return;

    SkimEngine::Options o;
    o.iqRate = rate;
    o.waitWhenBehind = true;
    o.workers = std::max(2u, std::thread::hardware_concurrency() / 2);
    if (!g_prefixes.empty()) o.hasRealPrefix = hasDxccPrefix;
    SkimEngine e(o);
    CHECK(e.loadModel(g_modelDir, g_stem));
    e.setSpan(centre, span->lowHz, span->highHz);

    const auto t0 = std::chrono::steady_clock::now();
    const int blk = 4096;
    std::vector<double> buf(2 * blk);
    std::vector<std::complex<float>> iq(blk);
    long long done = 0;
    while (done < (long long)(g_seconds * rate)) {
        int n = wav.read(buf.data(), blk);
        if (n <= 0 && wav.rewind()) n = wav.read(buf.data(), blk);
        if (n <= 0) break;
        for (int i = 0; i < n; ++i) iq[i] = {float(buf[2 * i]), float(buf[2 * i + 1])};
        e.process(iq.data(), n);
        done += n;
    }
    e.drain();
    const double wall = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();

    auto spots = e.spots();
    std::sort(spots.begin(), spots.end(), [](auto& a, auto& b) { return a.freqHz < b.freqHz; });
    std::printf("    %.0f s of IQ in %.1f s wall, %d workers; %zu rows, %zu Skim spots:\n",
                done / rate, wall, o.workers, e.rows().size(), spots.size());
    int noPrefix = 0;
    for (const auto& s : spots) {
        const bool real = g_prefixes.empty() || hasDxccPrefix(s.call);
        noPrefix += !real;
        std::printf("      %9.2f  %-10s %4.1f dB%s\n", s.freqHz / 1e3, s.call.c_str(), s.snrDb,
                    real ? "" : "  (no DXCC prefix)");
    }
    if (!g_prefixes.empty()) CHECK(noPrefix == 0);
    auto has = [&](const char* c) { return std::any_of(spots.begin(), spots.end(), [&](auto& s) { return s.call == c; }); };
    CHECK(spots.size() >= 30);
    CHECK(has("K0EU"));
    CHECK(has("N6XG"));
}

int main(int argc, char** argv) {
    if (argc < 4) { std::printf("usage: test_skim_playback <modelDir> <stem> <capture.wav> [seconds]\n"); return 2; }
    g_modelDir = argv[1]; g_stem = argv[2]; g_wav = argv[3];
    if (argc > 4) g_seconds = std::atof(argv[4]);
    if (argc > 5 && !loadPrefixes(argv[5])) { std::printf("no prefixes in %s\n", argv[5]); return 2; }
    return runAll();
}
