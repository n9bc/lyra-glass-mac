// CW Skim — Deep CW decoder pool (ticket 03).  Seam: SkimDecoderPool's public interface.
// Needs the Deep CW model: test_skim_decoder_pool <modelDir> [stem]
#include "dsp/skim/SkimDecoderPool.h"
#include "check.h"
#include "synth.h"
#include <algorithm>
#include <map>
#include <random>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

using lyra::dsp::skim::SkimDecoderPool;

static std::string g_modelDir, g_stem = "deepcw";

static std::string squash(const std::string& s) {
    std::string o;
    for (char c : s) { if (c == ' ' && (o.empty() || o.back() == ' ')) continue; o += c; }
    while (!o.empty() && o.back() == ' ') o.pop_back();
    return o;
}

struct Collector {
    std::mutex mx;
    std::map<int, std::string> text;
    void attach(SkimDecoderPool& p) {
        p.onText = [this](int ch, const std::string& t, int) { std::lock_guard<std::mutex> lk(mx); text[ch] += t; };
    }
};

// Feed each channel's audio in 160 ms blocks (the channelizer's block), then 3 s of silence.
static void feedAll(SkimDecoderPool& p, const std::map<int, std::vector<float>>& audio) {
    size_t longest = 0;
    for (auto& [id, a] : audio) longest = std::max(longest, a.size());
    const size_t total = longest + 3 * 3200, blk = 512;
    std::vector<float> zeros(blk, 0.f);
    for (size_t i = 0; i < total; i += blk)
        for (auto& [id, a] : audio) {
            if (i + blk <= a.size()) p.push(id, a.data() + i, int(blk));
            else p.push(id, zeros.data(), int(blk));
        }
    p.drain();
}

static SkimDecoderPool::Options playback() { SkimDecoderPool::Options o; o.waitWhenBehind = true; return o; }

TEST(three_channels_each_decode_their_own_text) {
    SkimDecoderPool p(playback());
    CHECK(p.loadModel(g_modelDir, g_stem));
    Collector c; c.attach(p);
    feedAll(p, {{1, skimtest::morseAudio("CQ TEST K0EU K0EU", 26, 600, 3200, 0.4, 0.02, 1)},
                {2, skimtest::morseAudio("CQ N6XG N6XG", 22, 600, 3200, 0.4, 0.02, 2)},
                {3, skimtest::morseAudio("TU NN7CW TEST", 30, 600, 3200, 0.4, 0.02, 3)}});
    std::printf("    1: \"%s\"\n    2: \"%s\"\n    3: \"%s\"\n", squash(c.text[1]).c_str(),
                squash(c.text[2]).c_str(), squash(c.text[3]).c_str());
    CHECK(squash(c.text[1]) == "CQ TEST K0EU K0EU");
    CHECK(squash(c.text[2]) == "CQ N6XG N6XG");
    CHECK(squash(c.text[3]) == "TU NN7CW TEST");
}

TEST(a_long_exchange_keeps_its_word_gaps) {
    SkimDecoderPool p(playback());
    CHECK(p.loadModel(g_modelDir, g_stem));
    Collector c; c.attach(p);
    const std::string sent = "CQ TEST K0EU K0EU TU N6XG 5NN 4 TU K0EU CQ TEST K0EU K0EU TU VE3NZ 5NN 4 TU K0EU CQ TEST K0EU";
    feedAll(p, {{1, skimtest::morseAudio(sent, 32, 600, 3200, 0.4, 0.02, 11)}});
    std::printf("    \"%s\"\n", squash(c.text[1]).c_str());
    CHECK(squash(c.text[1]) == sent);
}

// The audio time (s) at which each character of a channel's text came out.
// Every push is decoded before the next, so the result doesn't hang on how
// fast this machine is.
static std::vector<std::pair<char, double>> timed(SkimDecoderPool& p, const std::vector<float>& audio, double tailS) {
    std::vector<std::pair<char, double>> out;
    double nowS = 0;
    p.onText = [&](int, const std::string& t, int) { for (char ch : t) out.push_back({ch, nowS}); };
    std::vector<float> a = audio;
    a.resize(a.size() + size_t(tailS * 3200), 0.f);
    const size_t blk = 512;
    for (size_t i = 0; i + blk <= a.size(); i += blk) {
        nowS = double(i + blk) / 3200;
        p.push(1, a.data() + i, int(blk));
        p.drain();
    }
    return out;
}

TEST(a_letter_comes_out_in_the_first_window_that_ends_half_a_second_after_it) {
    SkimDecoderPool p(playback());
    CHECK(p.loadModel(g_modelDir, g_stem));
    // A row of K's is easy to time: at 20 WPM the dit is 60 ms, the first K
    // starts after 10 dits and lasts 9, and the next one ends 12 dits later.
    const auto got = timed(p, skimtest::morseAudio(std::string(40, 'K'), 20, 600, 3200, 0.4, 0.02, 3), 4);
    std::vector<double> lag;
    double end = 19 * 0.06;
    for (auto [ch, at] : got) {
        if (ch == ' ') continue;
        CHECK(ch == 'K');
        lag.push_back(at - end);
        end += 12 * 0.06;
    }
    CHECK(lag.size() == 40);
    std::sort(lag.begin(), lag.end());
    std::printf("    lag %.2f to %.2f s\n", lag.front(), lag.back());
    CHECK(lag.front() > 0.3);
    CHECK(lag.back() < 0.5 + 2.08 + 0.1);        // the guard and a cadence (2 s in 0.16 s blocks)
}

TEST(two_short_transmissions_are_whole_and_apart) {
    // Wherever the windows fall: nothing lost at the end of either, nothing
    // twice, and a space between them although no window holds both.
    for (int shift = 0; shift < 8; ++shift) {
        std::vector<float> a(size_t(shift * 800), 0.f);
        const auto one = skimtest::morseAudio("TU K0EU", 24, 600, 3200, 0.4, 0.02, 4);
        const auto two = skimtest::morseAudio("CQ N6XG", 24, 600, 3200, 0.4, 0.02, 5);
        a.insert(a.end(), one.begin(), one.end());
        a.resize(a.size() + 9 * 3200, 0.f);
        a.insert(a.end(), two.begin(), two.end());
        SkimDecoderPool q(playback());
        CHECK(q.loadModel(g_modelDir, g_stem));
        std::string text;
        for (auto [ch, at] : timed(q, a, 12)) text += ch;
        std::printf("    +%.2f s: \"%s\"\n", shift * 0.25, text.c_str());
        CHECK(squash(text) == "TU K0EU CQ N6XG");
        CHECK(text.find("  ") == std::string::npos);
        CHECK(text.empty() || text[0] != ' ');
    }
}

TEST(a_channel_of_noise_emits_nothing) {
    SkimDecoderPool p(playback());
    CHECK(p.loadModel(g_modelDir, g_stem));
    Collector c; c.attach(p);
    std::vector<float> noise = skimtest::morseAudio("", 20, 600, 3200, 0.0, 0.05, 9);
    noise.resize(20 * 3200);
    std::mt19937 rng(5); std::normal_distribution<float> g(0.f, 0.05f);
    for (auto& v : noise) v = g(rng);
    feedAll(p, {{1, noise}});
    CHECK(c.text[1].empty());
}

// A band full of signals can hold more channels than the workers can decode
// every 2 s (80 m on 2026-12-05: ~150 channels, two workers at ~65 ms a
// window, so nearly half of all windows were skipped and every station lost
// copy).  The pool decodes at most maxChannels: channels that are copying
// first, then ones not yet tried, strongest first.
static SkimDecoderPool::Options capped(int maxChannels) {
    SkimDecoderPool::Options o = playback(); o.workers = 1; o.maxChannels = maxChannels; return o;
}

TEST(over_budget_the_strongest_copying_channels_are_decoded) {
    SkimDecoderPool p(capped(2));
    CHECK(p.loadModel(g_modelDir, g_stem));
    Collector c; c.attach(p);
    p.setStrength(1, 30); p.setStrength(2, 25); p.setStrength(3, 10); p.setStrength(4, 5);
    feedAll(p, {{1, skimtest::morseAudio("CQ TEST K0EU K0EU", 26, 600, 3200, 0.4, 0.02, 1)},
                {2, skimtest::morseAudio("CQ N6XG N6XG", 22, 600, 3200, 0.4, 0.02, 2)},
                {3, skimtest::morseAudio("TU NN7CW TEST", 30, 600, 3200, 0.4, 0.02, 3)},
                {4, skimtest::morseAudio("CQ VE3NZ VE3NZ", 24, 600, 3200, 0.4, 0.02, 4)}});
    std::printf("    1: \"%s\"  2: \"%s\"  3: \"%s\"  4: \"%s\"\n", squash(c.text[1]).c_str(),
                squash(c.text[2]).c_str(), squash(c.text[3]).c_str(), squash(c.text[4]).c_str());
    CHECK(squash(c.text[1]) == "CQ TEST K0EU K0EU");
    CHECK(squash(c.text[2]) == "CQ N6XG N6XG");
    CHECK(c.text[3].empty());
    CHECK(c.text[4].empty());
}

TEST(a_strong_channel_that_copies_nothing_gives_its_place_to_a_weaker_one) {
    SkimDecoderPool p(capped(2));
    CHECK(p.loadModel(g_modelDir, g_stem));
    Collector c; c.attach(p);
    std::vector<float> noise(40 * 3200);
    std::mt19937 rng(5); std::normal_distribution<float> g(0.f, 0.05f);
    for (auto& v : noise) v = g(rng);
    p.setStrength(1, 30); p.setStrength(2, 28); p.setStrength(3, 10);
    feedAll(p, {{1, skimtest::morseAudio("CQ CQ CQ DE K0EU K0EU K0EU K CQ CQ CQ DE K0EU K0EU K0EU K CQ CQ DE K0EU K", 18, 600, 3200, 0.4, 0.02, 1)},
                {2, noise},
                {3, skimtest::morseAudio("CQ CQ CQ DE W1AW W1AW W1AW K CQ CQ CQ DE W1AW W1AW W1AW K CQ CQ DE W1AW K", 18, 600, 3200, 0.4, 0.02, 3)}});
    std::printf("    1: \"%s\"\n    3: \"%s\"\n", squash(c.text[1]).c_str(), squash(c.text[3]).c_str());
    CHECK(c.text[1].find("K0EU") != std::string::npos);
    CHECK(c.text[2].empty());
    CHECK(c.text[3].find("W1AW") != std::string::npos);
}

TEST(the_end_of_a_copy_comes_out_when_its_channel_goes_over_budget) {
    // Channel 1 is given its three windows, and sends its first letters in the
    // last of them.  Then channel 2 takes the only place, and channel 1 is
    // decoded again when that is removed, half a minute later.  The letters
    // that were too young must not wait for that and lead the next station's.
    SkimDecoderPool p(capped(1));
    CHECK(p.loadModel(g_modelDir, g_stem));
    std::string text;
    std::vector<double> at;                        // audio time each character of channel 1 came
    double nowS = 0;
    p.onText = [&](int ch, const std::string& t, int) { if (ch == 1) { text += t; at.resize(text.size(), nowS); } };
    std::vector<float> one(size_t(4.5 * 3200), 0.f);
    const auto tu = skimtest::morseAudio("TU", 18, 600, 3200, 0.4, 0.02, 4);
    one.insert(one.end(), tu.begin(), tu.end());
    const double sentS = double(one.size()) / 3200;
    one.resize(40 * 3200, 0.f);
    const auto cq = skimtest::morseAudio("CQ N6XG", 24, 600, 3200, 0.4, 0.02, 5);
    one.insert(one.end(), cq.begin(), cq.end());
    one.resize(one.size() + 12 * 3200, 0.f);
    const auto two = skimtest::morseAudio("CQ CQ DE W1AW W1AW K CQ CQ DE W1AW W1AW K CQ CQ DE W1AW W1AW K", 22, 600, 3200, 0.4, 0.02, 6);
    p.setStrength(1, 30); p.setStrength(2, 10);
    const size_t blk = 512;
    for (size_t i = 0; i + blk <= one.size(); i += blk) {
        nowS = double(i + blk) / 3200;
        p.push(1, one.data() + i, int(blk));
        if (nowS < 36 && i + blk <= two.size()) p.push(2, two.data() + i, int(blk));
        else p.removeChannel(2);
        p.drain();
    }
    std::printf("    \"%s\", U at %.1f s (sent by %.1f s)\n", text.c_str(), at.size() > 1 ? at[1] : -1.0, sentS);
    CHECK(squash(text) == "TU CQ N6XG");
    CHECK(at.size() > 1 && at[1] < sentS + 6 + 2.1 + 0.2);          // out of the window, and a cadence
}

TEST(a_missing_model_is_an_error_not_a_crash) {
    SkimDecoderPool p;
    CHECK(!p.loadModel("/nonexistent/models"));
    CHECK(!p.ready());
    CHECK(!p.lastError().empty());
    float z[512] = {};
    p.push(1, z, 512);          // harmless while not ready
    p.drain();
}

int main(int argc, char** argv) {
    if (argc < 2) { std::printf("usage: %s <modelDir> [stem]\n", argv[0]); return 2; }
    g_modelDir = argv[1];
    if (argc > 2) g_stem = argv[2];
    return runAll();
}
