// Unit test for recorder/BandSource and recorder/BandFiles: replaying the
// band history and saved files, moving about in them, and saving while both
// the radio and a replay go on.  Everything is in a temporary folder.
//   ctest --test-dir build -R '^band_source$'

#include "recorder/BandFiles.h"
#include "recorder/BandSource.h"
#include "recorder/WavStreamWriter.h"

#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <thread>
#include <unistd.h>

using namespace lyra::recorder;
namespace fs = std::filesystem;

static int failures = 0;
#define CHECK(c) do { if (!(c)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #c); ++failures; } } while (0)

static constexpr uint64_t F = BandRing::kFrames;
static double wantI(uint64_t k) { return double(int32_t((k * 7919u) & 0xFFFFFF) - 0x800000) / 8388608.0; }
static double wantQ(uint64_t k) { return double(int32_t((k * 104729u + 5u) & 0xFFFFFF) - 0x800000) / 8388608.0; }

static void feed(BandHistory &h, uint64_t firstBlock, uint64_t blocks, BandMark m, int rate = 96000) {
    std::vector<double> b(2 * F);
    const int64_t t0 = m.utcMs;
    for (uint64_t j = 0; j < blocks; ++j) {
        const uint64_t k0 = (firstBlock + j) * F;
        for (uint64_t i = 0; i < F; ++i) { b[2 * i] = wantI(k0 + i); b[2 * i + 1] = wantQ(k0 + i); }
        m.utcMs = t0 + int64_t(j * F * 1000 / uint64_t(rate));
        h.feed(int(F), b.data(), m);
    }
}

// Plays n frames; true if they are the frames from `first` on.
static bool plays(BandSource &s, uint64_t first, int n) {
    std::vector<double> b(size_t(2 * n));
    int got = 0;
    while (got < n) got += s.read(b.data() + 2 * got, std::min(512, n - got));
    for (int i = 0; i < n; ++i)
        if (b[size_t(2 * i)] != wantI(first + uint64_t(i)) || b[size_t(2 * i + 1)] != wantQ(first + uint64_t(i))) return false;
    return true;
}
static bool silent(BandSource &s) {
    std::vector<double> b(1024, 1.0);
    if (s.read(b.data(), 512) != 512) return false;
    for (double v : b) if (v != 0.0) return false;
    return true;
}
static void writeText(const fs::path &p, const std::string &t) { std::ofstream(p) << t; }
static size_t filesIn(const fs::path &d) { size_t n = 0; for (auto &e : fs::directory_iterator(d)) { (void)e; ++n; } return n; }

int main() {
    const fs::path dir = fs::temp_directory_path() / ("lyra_band_source_" + std::to_string(::getpid()));
    fs::create_directories(dir);
    const int64_t t0 = 1795917600000;               // 2026-11-29T02:00:00Z
    const int usb = bandModeIndex("USB"), cwl = bandModeIndex("CWL");
    std::vector<int64_t> centres;

    {   // The history: from any point, across a change of band, up to now.
        BandHistory h;
        h.start(96000, 4, 1);
        feed(h, 0, 10, {7030000, 7031000, cwl, t0});
        feed(h, 10, 10, {14100000, 14200000, usb, t0 + 60000});   // a minute sent
        HistorySource s(h.ring());
        s.onCentre = [&](const BandMark &m) { centres.push_back(m.centerHz); };
        CHECK(s.begin() == 0 && s.end() == 20 * F);
        s.seek(8 * F + 100);
        CHECK(s.position() == 8 * F + 100);
        CHECK(plays(s, 8 * F + 100, int(3 * F)));
        CHECK(s.position() == 11 * F + 100);
        CHECK((centres == std::vector<int64_t>{7030000, 14100000}));
        const BandMark m = s.markAt(10 * F + 96);
        CHECK(m.centerHz == 14100000 && m.dialHz == 14200000 && m.mode == usb && m.utcMs == t0 + 60001);
        s.seek(9 * F);                              // back over the change
        CHECK(plays(s, 9 * F, 512));
        CHECK(centres.size() == 3 && centres.back() == 7030000);
        s.seek(19 * F);
        CHECK(plays(s, 19 * F, int(F)));
        CHECK(silent(s) && s.position() == 20 * F); // waits for more
        feed(h, 20, 1, {14100000, 14200000, usb, t0});
        CHECK(plays(s, 20 * F, int(F)));
        s.seek(1000 * F);                           // not there yet: now
        CHECK(silent(s) && s.position() == 21 * F);
        // Overtaken: on from the oldest there is.
        s.seek(0);
        feed(h, 21, 1000, {14100000, 14200000, usb, t0});
        CHECK(plays(s, s.begin(), 512));
    }

    BandHistory h;
    h.start(96000, 10, 1);
    feed(h, 0, 10, {7030000, 7031000, cwl, t0 + 250});
    feed(h, 10, 10, {7030000, 7032500, cwl, t0 + 250 + 10 * int64_t(F) * 1000 / 96000});
    feed(h, 20, 10, {14100000, 14200000, usb, t0 + 60000});
    std::string saved;
    {   // Saved exactly, with its marks, while the radio and a replay go on.
        HistorySource s(h.ring());
        s.seek(2 * F);
        BandSaved r;
        std::thread saver([&] { r = saveBand(*h.ring(), 5 * F + 10, 30 * F, (dir / "a").string()); });
        CHECK(plays(s, 2 * F, int(20 * F)));
        feed(h, 30, 5, {14100000, 14200000, usb, t0});
        saver.join();
        CHECK(r.error.empty());
        CHECK(fs::path(r.path).filename() == "Lyra_IQ_20261129T020000Z_7030000Hz_96000sps.wav");
        CHECK(std::fabs(r.seconds - 25.0 * double(F) / 96000) < 1e-9);
        CHECK(filesIn(dir / "a") == 2);
        saved = r.path;
        CHECK(iqFileCenterHz(saved) == 7030000);    // the older reader's way

        std::string err;
        auto f = FileSource::open(saved, &err);
        CHECK(f && err.empty());
        CHECK(f->sampleRate() == 96000 && f->end() == 25 * F);
        centres.clear();
        int ended = 0;
        f->onCentre = [&](const BandMark &m) { centres.push_back(m.centerHz); };
        f->onEnded = [&] { ++ended; };
        CHECK(plays(*f, 5 * F, int(25 * F)));
        CHECK((centres == std::vector<int64_t>{7030000, 14100000}));
        CHECK(ended == 0);
        CHECK(silent(*f) && silent(*f) && ended == 1);   // told once
        CHECK(f->position() == 25 * F);
        f->seek(14 * F);
        CHECK(plays(*f, 19 * F, int(2 * F)));
        CHECK(f->markAt(0).dialHz == 7031000 && f->markAt(5 * F).dialHz == 7032500);
        CHECK(f->markAt(15 * F).dialHz == 14200000 && f->markAt(15 * F).mode == usb);
        CHECK(std::llabs(f->markAt(0).utcMs - (t0 + 250 + 5 * int64_t(F) * 1000 / 96000)) <= 1);
        CHECK(f->markAt(15 * F + 96).utcMs == t0 + 60001);
        // Few marks: one for each change, not one for each block.
        std::ifstream js(saved + ".json");
        std::string t((std::istreambuf_iterator<char>(js)), {});
        size_t n = 0;
        for (size_t at = 0; (at = t.find("\"dialHz\"", at)) != std::string::npos; ++at) ++n;
        CHECK(n == 3);

        // The same second again: a second file, the first untouched.
        const BandSaved again = saveBand(*h.ring(), 5 * F, 6 * F, (dir / "a").string());
        CHECK(!again.path.empty() && again.path != saved && filesIn(dir / "a") == 4);
        CHECK(FileSource::open(saved, &err)->end() == 25 * F);
    }
    {   // Failures: said in words, nothing left behind.
        std::atomic<bool> cancel{true};
        fs::create_directories(dir / "b");
        CHECK(saveBand(*h.ring(), 0, F, (dir / "b").string(), &cancel).path.empty());
        CHECK(filesIn(dir / "b") == 0);
        BandHistory e;
        e.start(96000, 4, 1);
        CHECK(!saveBand(*e.ring(), 0, 0, (dir / "b").string()).error.empty());
        writeText(dir / "file", "x");
        CHECK(!saveBand(*h.ring(), 0, F, (dir / "file").string()).error.empty());
        std::string err;
        CHECK(!FileSource::open((dir / "none.wav").string(), &err) && !err.empty());
        writeText(dir / "b/_7030000Hz.wav", "not a wav");
        CHECK(!FileSource::open((dir / "b/_7030000Hz.wav").string(), &err));
    }
    auto wav = [&](const fs::path &p, int rate, int frames) {
        fs::create_directories(p.parent_path());
        WavStreamWriter w;
        w.open(p.string(), 2, rate);
        std::vector<float> v(size_t(2 * frames));
        for (int i = 0; i < frames; ++i) { v[size_t(2 * i)] = 0.25f; v[size_t(2 * i + 1)] = 0.5f; }
        w.write(v.data(), frames);
        w.close();
    };
    {   // An older capture of Lyra's has no marks; another program's is turned
        // round, for the HL2's spectrum runs the other way.
        std::string err;
        double iq[2];
        wav(dir / "c/Lyra_IQ_20261129T020000Z_7030000Hz_96000sps.wav", 96000, 96000);
        auto f = FileSource::open((dir / "c/Lyra_IQ_20261129T020000Z_7030000Hz_96000sps.wav").string(), &err);
        CHECK(f && f->read(iq, 1) == 1 && iq[0] == 0.25 && iq[1] == 0.5);
        CHECK(f->markAt(960).centerHz == 7030000 && f->markAt(960).dialHz == 0 && f->markAt(960).mode == -1);
        CHECK(f->markAt(960).utcMs == t0 + 10);
        wav(dir / "c/SDRSharp_20261129_020000Z_7030000Hz_IQ.wav", 192000, 1920);
        f = FileSource::open((dir / "c/SDRSharp_20261129_020000Z_7030000Hz_IQ.wav").string(), &err);
        CHECK(f && f->read(iq, 1) == 1 && iq[0] == 0.25 && iq[1] == -0.5);
        // The centre from the header alone, as HDSDR writes it.
        CHECK(writeIqWav16Compat((dir / "c/Lyra_IQ_20261129T020000Z_7030000Hz_96000sps.wav").string(),
                                 (dir / "c/hdsdr.wav").string(), 7055000, "2026-11-29T02:00:00Z"));
        f = FileSource::open((dir / "c/hdsdr.wav").string(), &err);
        CHECK(f && f->markAt(0).centerHz == 7055000);
        // No centre, or a rate RX1 can't run at.
        wav(dir / "c/plain.wav", 96000, 960);
        CHECK(!FileSource::open((dir / "c/plain.wav").string(), &err) && err.find("frequency") != std::string::npos);
        wav(dir / "c/x_7030000Hz.wav", 48000, 960);
        CHECK(!FileSource::open((dir / "c/x_7030000Hz.wav").string(), &err) && err.find("48") != std::string::npos);
        // A sidecar that makes no sense falls back to the name.
        writeText(dir / "c/SDRSharp_20261129_020000Z_7030000Hz_IQ.wav.json", "{ \"marks\": [ 3, {} ], oops");
        f = FileSource::open((dir / "c/SDRSharp_20261129_020000Z_7030000Hz_IQ.wav").string(), &err);
        CHECK(f && f->markAt(0).centerHz == 7030000);
    }
    {   // Files from elsewhere can hold anything: refused or cleaned, no crash.
        std::string err;
        const std::string big(40, '9');
        wav(dir / ("e/_" + big + "Hz.wav"), 96000, 960);
        CHECK(!FileSource::open((dir / ("e/_" + big + "Hz.wav")).string(), &err));
        wav(dir / "e/_7030000Hz.wav", 96000, 960);
        writeText(dir / "e/_7030000Hz.wav.json", "{\"centerHz\": " + big + ", \"marks\": [{\"frame\": 0, \"centerHz\": 1e300}]}");
        CHECK(listBands((dir / "e").string()).size() <= 1);
        WavStreamWriter w;
        w.open((dir / "e/nan_7030000Hz.wav").string(), 2, 96000);
        const float bad[4] = {NAN, INFINITY, 1e30f, 0.5f};
        w.write(bad, 2);
        w.close();
        double iq[4];
        auto f = FileSource::open((dir / "e/nan_7030000Hz.wav").string(), &err);
        CHECK(f && f->read(iq, 2) == 2);
        for (double v : iq) CHECK(std::fabs(v) <= 1.0);
    }
    {   // The list: newest first, without copies, part files or a capture
        // that is still running (no sidecar yet).
        fs::create_directories(dir / "d");
        BandHistory k;
        k.start(96000, 4, 1);
        feed(k, 0, 5, {7030000, 7031000, cwl, t0});
        const auto one = saveBand(*k.ring(), 0, 5 * F, (dir / "d").string());
        feed(k, 5, 5, {14100000, 14200000, usb, t0 + 3600000});
        const auto two = saveBand(*k.ring(), 5 * F, 10 * F, (dir / "d").string());
        wav(dir / "d/Lyra_IQ_20261130T020000Z_7030000Hz_96000sps.wav", 96000, 96);
        wav(dir / "d/Lyra_IQ_20261129T020000Z_7030000Hz_96000sps_16bit.wav", 96000, 96);
        writeText(dir / "d/x.wav.part", "");
        const auto l = listBands((dir / "d").string());
        CHECK(l.size() == 2 && l[0].path == two.path && l[1].path == one.path);
        CHECK(l.size() == 2 && l[0].start.dialHz == 14200000 && l[0].start.mode == usb && l[0].rate == 96000);
        CHECK(l.size() == 2 && std::fabs(l[1].seconds - 5.0 * double(F) / 96000) < 1e-9);
        CHECK(listBands((dir / "nowhere").string()).empty());
    }
    {   // Through the player: the radio stays out until the replay is put away.
        auto &tap = IqTap::instance();
        std::string err;
        auto f = FileSource::open(saved, &err);
        std::atomic<bool> ended{false};
        f->onEnded = [&] { ended = true; };
        std::atomic<uint64_t> frames{0};
        CHECK(!tap.radioHeld());
        tap.holdRadio(true);
        CHECK(tap.radioHeld());
        CHECK(tap.startPlayback(f, [&](int n, const double *) { frames += uint64_t(n); }, false));
        for (int i = 0; i < 400 && !ended; ++i) std::this_thread::sleep_for(std::chrono::milliseconds(10));
        CHECK(ended && frames >= 25 * F);
        CHECK(tap.playbackActive());                // silence, not the radio
        tap.stopPlayback();
        CHECK(tap.radioHeld());
        tap.holdRadio(false);
        CHECK(!tap.radioHeld());
    }
    fs::remove_all(dir);
    std::printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    return failures ? 1 : 0;
}
