// Synthetic IQ for the CW Skim tests: noise, keyed CW tones and carriers.
#pragma once
#include <cmath>
#include <algorithm>
#include <complex>
#include <random>
#include <string>
#include <vector>

namespace skimtest {

struct Tone { double offsetHz; double amp; bool keyed; double wpm = 22; };

// n samples at rate, centred at 0 Hz; tones at offsetHz from the centre.
inline std::vector<std::complex<float>> makeIq(double rate, double seconds,
                                               const std::vector<Tone>& tones,
                                               double noiseRms = 0.01, unsigned seed = 1) {
    const int n = int(rate * seconds);
    std::vector<std::complex<float>> x(n);
    std::mt19937 rng(seed);
    std::normal_distribution<float> g(0.f, float(noiseRms / std::sqrt(2.0)));
    for (auto& s : x) s = {g(rng), g(rng)};
    for (const Tone& t : tones) {
        const double ditS = 1.2 / t.wpm;
        // "-.-." style pattern: dah dit dah dit, letter gap, repeat
        const int pat[] = {3, 1, 1, 1, 3, 1, 1, 3};   // on, off, on, off, ... in dits
        double cycle = 0; for (int p : pat) cycle += p * ditS;
        for (int i = 0; i < n; ++i) {
            const double ts = i / rate;
            double env = 1.0;
            if (t.keyed) {
                // 5 ms raised-cosine edges, like a real transmitter's keying shaping
                double ph = std::fmod(ts, cycle), acc = 0; int k = 0;
                for (; k < 8; ++k) { acc += pat[k] * ditS; if (ph < acc) break; }
                const double start = acc - pat[k] * ditS, intoEl = ph - start, left = acc - ph;
                const double edge = std::min(1.0, std::min(intoEl, left) / 0.005);
                env = (k % 2) == 0 ? 0.5 - 0.5 * std::cos(M_PI * edge) : 0.0;
            }
            if (env > 0) x[i] += std::polar(float(t.amp * env), float(2 * M_PI * t.offsetHz * ts));
        }
    }
    return x;
}

inline const char* morseFor(char c) {
    static const char* letters[26] = {".-", "-...", "-.-.", "-..", ".", "..-.", "--.", "....", "..", ".---",
        "-.-", ".-..", "--", "-.", "---", ".--.", "--.-", ".-.", "...", "-", "..-", "...-", ".--", "-..-", "-.--", "--.."};
    static const char* digits[10] = {"-----", ".----", "..---", "...--", "....-", ".....", "-....", "--...", "---..", "----."};
    if (c >= 'A' && c <= 'Z') return letters[c - 'A'];
    if (c >= '0' && c <= '9') return digits[c - '0'];
    return "";
}

// Keyed CW audio for `text` at `rate` (spaces are word gaps), 5 ms edges,
// tone at toneHz, standard 1/3/7 spacing, with a little noise.
inline std::vector<float> morseAudio(const std::string& text, double wpm, double toneHz = 600,
                                     double rate = 3200, double amp = 0.4, double noise = 0.02,
                                     unsigned seed = 7) {
    const int dit = int(std::lround(1.2 / wpm * rate)), ramp = int(0.005 * rate) + 1;
    std::vector<float> out;
    std::mt19937 rng(seed);
    std::normal_distribution<double> g(0.0, noise);
    double ph = 0;
    auto emit = [&](int units, bool on) {
        const int n = units * dit;
        for (int i = 0; i < n; ++i) {
            double env = on ? std::min({1.0, double(i) / ramp, double(n - i) / ramp}) : 0.0;
            out.push_back(float(amp * env * std::sin(ph) + g(rng)));
            ph += 2 * M_PI * toneHz / rate;
        }
    };
    emit(10, false);
    for (char c : text) {
        if (c == ' ') { emit(4, false); continue; }
        for (const char* p = morseFor(c); *p; ++p) { emit(*p == '.' ? 1 : 3, true); emit(1, false); }
        emit(2, false);
    }
    return out;
}

// Keyed CW in IQ: `text` sent as a carrier at offsetHz from the centre, 5 ms
// edges, standard spacing; added into x (which sets the length and rate).
inline void addMorseIq(std::vector<std::complex<float>>& x, double rate, double offsetHz,
                       const std::string& text, double wpm, double amp, double startS = 0.2) {
    const double dit = 1.2 / wpm;
    std::vector<std::pair<double, double>> on;   // keyed intervals, seconds
    double t = startS;
    for (char c : text) {
        if (c == ' ') { t += 4 * dit; continue; }
        for (const char* p = morseFor(c); *p; ++p) {
            const double len = (*p == '.' ? 1 : 3) * dit;
            on.push_back({t, t + len});
            t += len + dit;
        }
        t += 2 * dit;
    }
    for (auto [a, b] : on) {
        const int i0 = std::max(0, int(a * rate)), i1 = std::min(int(x.size()), int(b * rate));
        for (int i = i0; i < i1; ++i) {
            const double ts = i / rate;
            const double edge = std::min(1.0, std::min(ts - a, b - ts) / 0.005);
            const double env = 0.5 - 0.5 * std::cos(M_PI * edge);
            // Phase in double, wrapped: a float phase over tens of seconds smears spurs over the band.
            x[i] += std::polar(float(amp * env), float(std::fmod(2 * M_PI * offsetHz * ts, 2 * M_PI)));
        }
    }
}

}  // namespace skimtest
