// End-to-end test for lyra::dsp::DeepCwDecoder.  Qt-free.
//   cmake --build build --target test_deepcw_decoder
//   build/test_deepcw_decoder <modelDir> [stem]
//
// <modelDir> holds <stem>.onnx + <stem>.onnx.json: "model" for a deepcw-engine
// checkout, "deepcw" (the default) for Lyra's installed copy.  ctest passes
// both when LYRA_DEEPCW_MODEL_DIR is set.
//
// Synthesises lightly-noised CW at 48 kHz and streams it through the decoder
// in REAL TIME (the worker re-decodes on a wall-clock tick, so feeding faster
// would skip windows), then checks the committed copy against the sent text
// by character error rate.  Also checks the WPM estimate, how soon each letter
// is shown, a slower station answering a faster one, and that reset() clears
// the stream.

#include "dsp/deepcw/DeepCwDecoder.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <mutex>
#include <random>
#include <string>
#include <thread>
#include <vector>

using lyra::dsp::DeepCwDecoder;

namespace {

int g_fail = 0;
#define CHECK(cond, ...)                                                   \
    do {                                                                   \
        if (!(cond)) {                                                     \
            std::printf("FAIL %s:%d: ", __FILE__, __LINE__);               \
            std::printf(__VA_ARGS__);                                      \
            std::printf("\n");                                             \
            ++g_fail;                                                      \
        }                                                                  \
    } while (0)

constexpr double kPi = 3.14159265358979323846;
constexpr double kSr = 48000.0;

const char* morseFor(char c) {
    static const char* letters[26] = {
        ".-", "-...", "-.-.", "-..", ".", "..-.", "--.", "....", "..", ".---",
        "-.-", ".-..", "--", "-.", "---", ".--.", "--.-", ".-.", "...", "-",
        "..-", "...-", ".--", "-..-", "-.--", "--.."};
    static const char* digits[10] = {
        "-----", ".----", "..---", "...--", "....-",
        ".....", "-....", "--...", "---..", "----."};
    if (c >= 'A' && c <= 'Z') return letters[c - 'A'];
    if (c >= '0' && c <= '9') return digits[c - '0'];
    return "";
}

// On/off-keyed CW for `text` (spaces = word gaps), 5 ms raised-cosine edges
// so the keying has no clicks.  Standard spacing: 1 / 3 / 7 units.
// `ends` (optional) gets the end of each letter's last element, in seconds.
std::vector<float> synth(const std::string& text, double wpm, double tone,
                         double noiseStd, std::vector<double>* ends = nullptr) {
    const int ditN  = static_cast<int>(std::lround(1.2 / wpm * kSr));
    const int rampN = static_cast<int>(0.005 * kSr);
    std::vector<float> out;
    std::mt19937 rng(4242);
    std::normal_distribution<double> noise(0.0, noiseStd);
    double phase = 0.0;
    const double dphi = 2.0 * kPi * tone / kSr;

    auto emit = [&](int units, bool on) {
        const int n = units * ditN;
        for (int i = 0; i < n; ++i) {
            double env = 0.0;
            if (on) {
                env = 1.0;
                if (i < rampN)      env = 0.5 - 0.5 * std::cos(kPi * i / rampN);
                if (n - i < rampN)  env = 0.5 - 0.5 * std::cos(kPi * (n - i) / rampN);
            }
            out.push_back(static_cast<float>(0.4 * env * std::sin(phase) + noise(rng)));
            phase += dphi;
            if (phase > 2.0 * kPi) phase -= 2.0 * kPi;
        }
    };

    emit(20, false);
    for (char c : text) {
        if (c == ' ') { emit(4, false); continue; }   // +4 -> 7-unit word gap
        for (const char* p = morseFor(c); *p; ++p) {
            emit(*p == '.' ? 1 : 3, true);
            emit(1, false);
        }
        if (ends) ends->push_back(static_cast<double>(out.size() - ditN) / kSr);
        emit(2, false);                                // +2 -> 3-unit char gap
    }
    return out;
}

// Levenshtein distance, for the character error rate.
size_t editDistance(const std::string& a, const std::string& b) {
    std::vector<size_t> prev(b.size() + 1), cur(b.size() + 1);
    for (size_t j = 0; j <= b.size(); ++j) prev[j] = j;
    for (size_t i = 1; i <= a.size(); ++i) {
        cur[0] = i;
        for (size_t j = 1; j <= b.size(); ++j)
            cur[j] = std::min({prev[j] + 1, cur[j - 1] + 1,
                               prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)});
        std::swap(prev, cur);
    }
    return prev[b.size()];
}

// Collapse runs of spaces and trim, so word-gap rendering doesn't count.
std::string normalise(const std::string& s) {
    std::string out;
    for (char c : s) {
        if (c == ' ' && (out.empty() || out.back() == ' ')) continue;
        out.push_back(c);
    }
    while (!out.empty() && out.back() == ' ') out.pop_back();
    return out;
}

// Stream `sig` in 100 ms blocks at real-time pace, then `tailS` of silence
// so the last characters age past the commit guard.
// `fedS` (optional) is kept at the seconds of audio handed over so far.
void streamRealTime(DeepCwDecoder& d, const std::vector<float>& sig, double tailS,
                    std::atomic<double>* fedS = nullptr) {
    const int block = static_cast<int>(0.1 * kSr);
    std::vector<float> all = sig;
    all.resize(sig.size() + static_cast<size_t>(tailS * kSr), 0.0f);
    auto next = std::chrono::steady_clock::now();
    for (size_t i = 0; i < all.size(); i += block) {
        const int n = static_cast<int>(std::min<size_t>(block, all.size() - i));
        if (fedS) fedS->store(static_cast<double>(i + n) / kSr);
        d.process(all.data() + i, n);
        next += std::chrono::milliseconds(100);
        std::this_thread::sleep_until(next);
    }
}

// How long after its last element each letter of `sent` was shown, shortest
// first.  `shown` is the copy, `at` the audio time each of its characters
// came.  A letter that wasn't copied is left out.
std::vector<double> lags(const std::string& sent, const std::vector<double>& ends,
                         const std::string& shown, const std::vector<double>& at) {
    std::vector<double> out;
    size_t k = 0;                                      // next character of `shown`
    size_t letter = 0;
    for (char c : sent) {
        if (c == ' ') continue;
        const double end = ends[letter++];
        size_t j = k;
        while (j < shown.size() && j < k + 3 && shown[j] != c) ++j;
        if (j >= shown.size() || shown[j] != c) continue;
        out.push_back(at[j] - end);
        k = j + 1;
    }
    std::sort(out.begin(), out.end());
    return out;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::printf("usage: %s <modelDir> [stem]\n", argv[0]);
        return 2;
    }
    const std::string dir  = argv[1];
    const std::string stem = argc > 2 ? argv[2] : "deepcw";

    DeepCwDecoder d;
    if (!d.loadModel(dir, stem)) {
        std::printf("FAIL: model load: %s\n", d.lastError().c_str());
        return 1;
    }
    d.setSampleRate(kSr);
    d.setToneHz(600.0);

    std::mutex mx;
    std::string got;
    std::vector<double> gotAt;                         // audio time of each character of `got`
    std::atomic<double> fedS{0.0};
    std::atomic<int> wpm{0};
    d.onText = [&](const std::string& t) {
        const double now = fedS.load();
        std::lock_guard<std::mutex> lk(mx);
        got += t;
        gotAt.resize(got.size(), now);
    };
    d.onWpm  = [&](int w) { wpm.store(w); };

    // 1) Clean-ish copy at 22 WPM on the operator's pitch.
    const std::string sent = "CQ CQ DE W1AW W1AW K";
    std::vector<double> ends;
    const std::vector<float> sig = synth(sent, 22.0, 600.0, 0.02, &ends);
    streamRealTime(d, sig, 4.0, &fedS);
    std::string copy;
    std::vector<double> lag;
    {
        std::lock_guard<std::mutex> lk(mx);
        copy = normalise(got);
        lag  = lags(sent, ends, got, gotAt);
    }
    const double cer = double(editDistance(copy, sent)) / double(sent.size());
    std::printf("sent:   \"%s\"\ncopied: \"%s\"\nCER %.1f%%, WPM estimate %d\n",
                sent.c_str(), copy.c_str(), 100.0 * cer, wpm.load());
    CHECK(cer <= 0.15, "character error rate %.2f > 0.15", cer);
    CHECK(copy.find("W1AW") != std::string::npos, "callsign W1AW not copied");
    CHECK(wpm.load() >= 16 && wpm.load() <= 28, "WPM estimate %d not near 22", wpm.load());

    // A letter is shown once the gap after it has been heard, not when it is
    // 1.3 s old (then it can come no sooner than ~1.2 s after its end).  A busy
    // machine only adds to the lag, so look at the letters it held up least.
    CHECK(lag.size() >= 8, "only %zu letters matched", lag.size());
    if (lag.size() >= 8) {
        std::printf("shown after: quickest quarter %.2f s, median %.2f s, slowest %.2f s\n",
                    lag[lag.size() / 4], lag[lag.size() / 2], lag.back());
        CHECK(lag[lag.size() / 4] < 1.0, "quickest quarter took %.2f s", lag[lag.size() / 4]);
        CHECK(lag.front() > 0.0, "a letter shown %.2f s before its end", -lag.front());
    }

    // 2) A much slower station answers, while the speed estimate still says 38
    // WPM: its first letter must not come out in pieces ("TTA 1ABC").  The
    // guard alone leaves a stray T before it, which this doesn't ask about.
    d.reset();
    { std::lock_guard<std::mutex> lk(mx); got.clear(); gotAt.clear(); }
    std::vector<float> over = synth("CQ TEST W1AW", 38.0, 600.0, 0.02);
    const std::vector<float> answer = synth("K1ABC", 13.0, 600.0, 0.02);
    // synth() starts with 20 dits of silence, 1.85 s here: keep 1.0 s of it.
    over.insert(over.end(), answer.begin() + static_cast<long>(0.85 * kSr), answer.end());
    streamRealTime(d, over, 3.0);
    {
        std::lock_guard<std::mutex> lk(mx);
        std::printf("38 WPM, then 13: \"%s\"\n", normalise(got).c_str());
        CHECK(got.find("K1ABC") != std::string::npos, "first letters of a slower station garbled: \"%s\"",
              got.c_str());
    }

    // 3) reset() drops the window: silence afterwards commits nothing new.
    d.reset();
    { std::lock_guard<std::mutex> lk(mx); got.clear(); gotAt.clear(); }
    streamRealTime(d, std::vector<float>(static_cast<size_t>(0.5 * kSr), 0.0f), 3.0);
    {
        std::lock_guard<std::mutex> lk(mx);
        CHECK(normalise(got).empty(), "text after reset on silence: \"%s\"", got.c_str());
    }

    d.stop();
    if (g_fail == 0) std::printf("PASS\n");
    return g_fail == 0 ? 0 : 1;
}
