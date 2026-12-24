// Unit test for recorder/IqTap: capture a synthetic IQ stream to a WAV, read
// it back bit-exact (float32), check the frame limit and sidecar centre, then
// play it into a sink and check pacing and order.
//   ctest --test-dir build -R '^iq_tap$'

#include "recorder/IqTap.h"

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <mutex>
#include <thread>
#include <vector>

using namespace lyra::recorder;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #c); ++failures; } } while (0)

int main() {
    namespace fs = std::filesystem;
    const fs::path dir = fs::temp_directory_path() / "lyra_iq_tap_test";
    fs::remove_all(dir);
    fs::create_directories(dir);

    constexpr int rate = 96000;
    constexpr uint64_t limit = 48000;             // 0.5 s
    auto &tap = IqTap::instance();

    // Two-tone-ish synthetic IQ: I = cos, Q = sin at 1 kHz, amplitude 0.5.
    auto sample = [](uint64_t k, int ch) {
        const double ph = 2.0 * M_PI * 1000.0 * double(k) / rate;
        return 0.5 * (ch == 0 ? std::cos(ph) : std::sin(ph));
    };

    std::atomic<bool> done{false};
    uint64_t doneFrames = 0, doneDropped = 1;
    bool doneOk = false;
    std::string doneCompat;
    // 2026-11-29T02:00:00Z, one file (segment = whole capture).
    const std::time_t t0utc = 1795917600;
    CHECK(iqUtcStamp(t0utc, true) == "20261129T020000Z");
    const std::string wav = (dir / "Lyra_IQ_20261129T020000Z_7030000Hz_96000sps.wav").string();
    CHECK(tap.startRecord(dir.string(), rate, 7030000, limit, 0, t0utc,
        [&](const std::string &, const std::string &c, uint64_t f, uint64_t d, bool ok) {
            doneCompat = c; doneFrames = f; doneDropped = d; doneOk = ok; done = true;
        }));
    CHECK(tap.recording());

    // Feed 63-frame datagrams (HL2 shape) well past the limit.
    std::vector<double> blk(2 * 63);
    uint64_t k = 0;
    for (int d = 0; d < 1000; ++d) {
        for (int i = 0; i < 63; ++i) {
            blk[2 * i] = sample(k + i, 0);
            blk[2 * i + 1] = sample(k + i, 1);
        }
        tap.feedRadio(63, blk.data());
        k += 63;
    }
    CHECK(!tap.recording());                      // stopped itself at the limit
    for (int i = 0; i < 200 && !done; ++i)
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    tap.stopRecord();
    CHECK(done);
    CHECK(doneOk);
    CHECK(doneFrames == limit);
    CHECK(doneDropped == 0);

    // Read back.
    IqWavReader r;
    std::string err;
    CHECK(r.open(wav, &err));
    CHECK(r.sampleRate() == rate);
    CHECK(r.frames() == limit);
    std::vector<double> back(2 * limit);
    CHECK(r.read(back.data(), int(limit)) == int(limit));
    double maxErr = 0;
    for (uint64_t i = 0; i < limit; ++i)
        for (int ch = 0; ch < 2; ++ch)
            maxErr = std::max(maxErr, std::fabs(back[2 * i + ch] -
                                                double(float(sample(i, ch)))));
    CHECK(maxErr == 0.0);
    CHECK(r.read(back.data(), 10) == 0);          // end of data
    CHECK(r.rewind());
    CHECK(r.read(back.data(), 10) == 10);
    r.close();

    // 16-bit copy: next to the float file, same frames, peak at -1 dBFS,
    // auxi chunk with the centre and rate, readable by our own reader.
    const std::string compat = (dir / "Lyra_IQ_20261129T020000Z_7030000Hz_96000sps_16bit.wav").string();
    CHECK(doneCompat == compat);
    CHECK(fs::exists(compat));
    {
        IqWavReader c;
        CHECK(c.open(compat, &err));
        CHECK(c.sampleRate() == rate);
        CHECK(c.frames() == limit);
        std::vector<double> v(2 * limit);
        CHECK(c.read(v.data(), int(limit)) == int(limit));
        double peak = 0, worst = 0;
        const double gain = 0.891 / 0.5;          // the synthetic peak is 0.5
        for (uint64_t i = 0; i < 2 * limit; ++i) {
            peak = std::max(peak, std::fabs(v[i]));
            worst = std::max(worst, std::fabs(v[i] -
                double(float(sample(i / 2, int(i % 2)))) * gain * 32767.0 / 32768.0));
        }
        CHECK(std::fabs(peak - 0.891) < 0.001);
        CHECK(worst < 1.0 / 32768.0);             // within rounding
        // Raw header: fmt PCM16, then auxi with CenterFreq + ADFrequency.
        std::FILE *f = std::fopen(compat.c_str(), "rb");
        uint8_t h[120];
        CHECK(std::fread(h, 1, sizeof h, f) == sizeof h);
        std::fclose(f);
        auto u32 = [&](int o) { return uint32_t(h[o]) | uint32_t(h[o+1]) << 8 |
                                       uint32_t(h[o+2]) << 16 | uint32_t(h[o+3]) << 24; };
        CHECK(std::memcmp(h + 36, "auxi", 4) == 0);
        CHECK(u32(40) == 68);
        CHECK(h[44] == (2026 & 0xFF) && h[45] == (2026 >> 8));   // start year
        CHECK(u32(44 + 32) == 7030000);           // CenterFreq
        CHECK(u32(44 + 36) == uint32_t(rate));    // ADFrequency
        CHECK(std::memcmp(h + 112, "data", 4) == 0);
    }
    CHECK(iqFileCenterHz(compat) == 7030000);

    // Centre: from the sidecar, and from the name when the sidecar is gone.
    CHECK(iqFileCenterHz(wav) == 7030000);
    const std::string other = (dir / "SDRSharp_20261129_020000Z_14025000Hz_IQ.wav").string();
    CHECK(iqFileCenterHz(other) == 14025000);
    CHECK(iqFileCenterHz((dir / "noname.wav").string()) == 0);

    // Playback: one pass (no loop), paced to real time, in order.
    auto reader = std::make_unique<IqWavReader>();
    CHECK(reader->open(wav));
    std::mutex m;
    std::vector<double> got;
    const auto t0 = std::chrono::steady_clock::now();
    CHECK(tap.startPlayback(std::move(reader),
        [&](int n, const double *iq) {
            std::lock_guard<std::mutex> lk(m);
            got.insert(got.end(), iq, iq + 2 * n);
        }, /*loop=*/false));
    CHECK(tap.playbackActive());
    for (int i = 0; i < 300 && tap.playbackActive(); ++i)
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
    const double secs = std::chrono::duration<double>(
        std::chrono::steady_clock::now() - t0).count();
    CHECK(!tap.playbackActive());
    tap.stopPlayback();
    CHECK(got.size() == 2 * limit);
    CHECK(secs > 0.45 && secs < 1.0);             // 0.5 s of IQ takes ~0.5 s
    bool same = got.size() == 2 * limit;
    for (size_t i = 0; same && i < got.size(); ++i)
        same = got[i] == double(float(sample(i / 2, int(i % 2))));
    CHECK(same);

    // Loop mode keeps going past the end until stopped.
    reader = std::make_unique<IqWavReader>();
    CHECK(reader->open(wav));
    std::atomic<uint64_t> looped{0};
    CHECK(tap.startPlayback(std::move(reader),
        [&](int n, const double *) { looped += uint64_t(n); }, /*loop=*/true));
    std::this_thread::sleep_for(std::chrono::milliseconds(700));
    CHECK(tap.playbackActive());
    tap.stopPlayback();
    CHECK(!tap.playbackActive());
    CHECK(looped > limit);

    // Split capture: 1.0 s in 0.25 s files -> 4 gapless files, named by
    // their own start second, whose concatenation is the input stream.
    {
        const fs::path sdir = dir / "split";
        fs::create_directories(sdir);
        std::mutex dm;
        std::vector<std::string> files;
        std::vector<uint64_t> fframes;
        CHECK(tap.startRecord(sdir.string(), rate, 7030000, 96000, 24000, t0utc,
            [&](const std::string &p, const std::string &, uint64_t f, uint64_t, bool ok) {
                std::lock_guard<std::mutex> lk(dm);
                CHECK(ok);
                files.push_back(p);
                fframes.push_back(f);
            }));
        uint64_t kk = 0;
        for (int d = 0; d < 2000 && tap.recording(); ++d) {
            for (int i = 0; i < 63; ++i) {
                blk[2 * i] = sample(kk + i, 0);
                blk[2 * i + 1] = sample(kk + i, 1);
            }
            tap.feedRadio(63, blk.data());
            kk += 63;
            if (d % 50 == 0) std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        tap.stopRecord();
        CHECK(files.size() == 4);
        bool allQuarter = fframes.size() == 4;
        for (uint64_t f : fframes) allQuarter = allQuarter && f == 24000;
        CHECK(allQuarter);
        // Part numbers keep files distinct and ordered within one second.
        CHECK(files.size() == 4 &&
              files[0] == (sdir / "Lyra_IQ_20261129T020000Z_7030000Hz_96000sps_p01.wav").string() &&
              files[3] == (sdir / "Lyra_IQ_20261129T020000Z_7030000Hz_96000sps_p04.wav").string());
        uint64_t idx = 0;
        bool contiguous = true;
        for (const auto &p : files) {
            IqWavReader rr;
            CHECK(rr.open(p));
            std::vector<double> v(2 * 24000);
            CHECK(rr.read(v.data(), 24000) == 24000);
            for (int i = 0; i < 2 * 24000 && contiguous; ++i)
                contiguous = v[size_t(i)] == double(float(sample(idx + uint64_t(i / 2), i % 2)));
            idx += 24000;
            CHECK(fs::exists(p + ".json"));
        }
        CHECK(contiguous);
    }

    // A bad file is refused with a reason.
    {
        std::FILE *f = std::fopen((dir / "bad.wav").string().c_str(), "wb");
        std::fputs("not a wav", f);
        std::fclose(f);
        IqWavReader bad;
        std::string why;
        CHECK(!bad.open((dir / "bad.wav").string(), &why));
        CHECK(!why.empty());
    }

    fs::remove_all(dir);
    if (failures == 0) std::printf("test_iq_tap: all checks passed\n");
    return failures == 0 ? 0 : 1;
}
