// Lyra — saved stretches of the band (see BandFiles.h).

#include "recorder/BandFiles.h"

#include "core/Json.h"
#include "recorder/BandSource.h"
#include "recorder/IqTap.h"
#include "recorder/WavStreamWriter.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <regex>
#include <system_error>

namespace lyra::recorder {

namespace fs = std::filesystem;
using lyra::core::Json;

namespace {

constexpr uint64_t F = BandRing::kFrames;
constexpr uint64_t kWavHeader = 44;                 // WavStreamWriter's

// Sending leaves a gap in the times; the clock's own jitter does not count.
constexpr int64_t kGapMs = 250;

bool isLyras(const std::string &path) {
    return fs::path(path).filename().string().rfind("Lyra_IQ_", 0) == 0;
}

// The centre in the "auxi" chunk (SpectraVue / HDSDR), after its two
// SYSTEMTIMEs.  0 if there is none.
int64_t auxiCenterHz(const std::string &path) {
    std::ifstream f(path, std::ios::binary);
    f.seekg(12);
    auto u32 = [](const unsigned char *p) {
        return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
    };
    unsigned char h[8], v[4];
    while (f.read(reinterpret_cast<char *>(h), 8)) {
        const uint32_t size = u32(h + 4);
        if (std::memcmp(h, "data", 4) == 0) break;
        if (std::memcmp(h, "auxi", 4) == 0 && size >= 36) {
            f.seekg(32, std::ios::cur);
            return f.read(reinterpret_cast<char *>(v), 4) ? int64_t(u32(v)) : 0;
        }
        f.seekg(std::streamoff(size) + (size & 1), std::ios::cur);
    }
    return 0;
}

// "20261129T020000" or "20261129_020000" in the name, which is UTC in Lyra's
// and in the other programs' names.  0 if there is none.
int64_t nameUtcMs(const std::string &path) {
    const std::string name = fs::path(path).filename().string();
    std::smatch m;
    if (!std::regex_search(name, m, std::regex("([0-9]{4})([0-9]{2})([0-9]{2})[T_]([0-9]{2})([0-9]{2})([0-9]{2})")))
        return 0;
    std::tm tm{};
    tm.tm_year = std::stoi(m[1]) - 1900;
    tm.tm_mon  = std::stoi(m[2]) - 1;
    tm.tm_mday = std::stoi(m[3]);
    tm.tm_hour = std::stoi(m[4]);
    tm.tm_min  = std::stoi(m[5]);
    tm.tm_sec  = std::stoi(m[6]);
    return int64_t(timegm(&tm)) * 1000;
}

Json sidecar(const std::string &wavPath) {
    std::ifstream js(wavPath + ".json");
    if (!js) return {};
    const std::string text((std::istreambuf_iterator<char>(js)), {});
    return Json::parse(text).value_or(Json());
}

Json marksJson(const BandMarks &marks) {
    Json::Array a;
    for (const auto &[frame, m] : marks)
        a.push_back(Json::Object{{"frame", Json(static_cast<long long>(frame))},
                                 {"utcMs", Json(static_cast<long long>(m.utcMs))},
                                 {"centerHz", Json(static_cast<long long>(m.centerHz))},
                                 {"dialHz", Json(static_cast<long long>(m.dialHz))},
                                 {"mode", Json(bandModeName(m.mode))}});
    return a;
}

} // namespace

BandSaved saveBand(const BandRing &ring, uint64_t from, uint64_t to, const std::string &dir,
                   const std::atomic<bool> *cancel) {
    const int      rate  = ring.rate();
    const uint64_t first = std::max(from / F, ring.oldest());
    const uint64_t last  = std::min((to + F - 1) / F, ring.head());
    if (last <= first) return {"", "There is nothing to save yet.", 0.0};

    std::error_code ec;
    fs::create_directories(dir, ec);
    if (ec || !fs::is_directory(dir, ec))
        return {"", "The recordings folder can't be used.", 0.0};
    const uint64_t frames = (last - first) * F;
    const uint64_t bytes  = frames * 8;
    if (const auto room = fs::space(dir, ec); !ec && room.available < bytes + (uint64_t(64) << 20))
        return {"", "There is not enough room on the disk to save this.", 0.0};

    BandMark mark = ring.mark(first);
    const std::string stem = dir + "/Lyra_IQ_" + iqUtcStamp(std::time_t(mark.utcMs / 1000), true) +
                             "_" + std::to_string(mark.centerHz) + "Hz_" + std::to_string(rate) + "sps";
    std::string path = stem + ".wav";
    for (int n = 2; fs::exists(path, ec) || fs::exists(path + ".part", ec); ++n)
        path = stem + "_" + std::to_string(n) + ".wav";
    const std::string part = path + ".part", json = path + ".json", jsonPart = json + ".part";

    auto fail = [&](const char *why) {
        fs::remove(part, ec);
        fs::remove(jsonPart, ec);
        return BandSaved{"", why, 0.0};
    };

    WavStreamWriter wav;
    if (!wav.open(part, 2, rate)) return fail("The recordings folder can't be written to.");
    std::vector<double> iq(2 * F);
    std::vector<float>  out(2 * F);
    BandMarks marks;
    for (uint64_t b = first; b < last; ++b) {
        if (cancel && cancel->load()) return fail("Saving was stopped.");
        if (!ring.read(b, iq.data(), &mark))
            return fail("The Mac was too slow to save this in time.");
        const uint64_t at = (b - first) * F;
        if (marks.empty()) {
            marks.emplace_back(at, mark);
        } else {
            const auto &[frame, was] = marks.back();
            const int64_t due = was.utcMs + int64_t((at - frame) * 1000 / uint64_t(rate));
            if (mark.centerHz != was.centerHz || mark.dialHz != was.dialHz ||
                mark.mode != was.mode || std::llabs(mark.utcMs - due) > kGapMs)
                marks.emplace_back(at, mark);
        }
        for (size_t i = 0; i < out.size(); ++i) out[i] = float(iq[i]);   // 24 bits fit
        if (!wav.write(out.data(), int(F))) return fail("The disk would not take the recording.");
    }
    // The last bytes only reach the disk on closing, so its size is the proof.
    if (!wav.close() || fs::file_size(part, ec) != kWavHeader + bytes || ec)
        return fail("The disk would not take the recording.");

    const double seconds = double(frames) / rate;
    const BandMark &start = marks.front().second;
    const Json about = Json::Object{
        {"format", Json("lyra-iq-1")},
        {"centerHz", Json(static_cast<long long>(start.centerHz))},
        {"sampleRate", Json(rate)},
        {"channels", Json("I=left, Q=right")},
        {"sampleFormat", Json("float32")},
        {"source", Json("RX1 DDC0 raw IQ, before DSP")},
        {"startUtc", Json(iqUtcStamp(std::time_t(start.utcMs / 1000), false))},
        {"frames", Json(static_cast<long long>(frames))},
        {"seconds", Json(seconds)},
        {"marks", marksJson(marks)}};
    {
        std::ofstream js(jsonPart, std::ios::trunc);
        js << about.dump(Json::Format::Indented);
        js.close();
        if (!js) return fail("The disk would not take the recording.");
    }
    // The sidecar first: a recording that can be seen is whole.
    fs::rename(jsonPart, json, ec);
    if (ec) return fail("The recordings folder can't be written to.");
    fs::rename(part, path, ec);
    if (ec) {
        std::error_code gone;
        fs::remove(json, gone);
        return fail("The recordings folder can't be written to.");
    }
    return {path, "", seconds};
}

bool readBandMarks(const std::string &wavPath, BandMarks *marks, bool *mirrored) {
    marks->clear();
    const Json js = sidecar(wavPath);
    *mirrored = !isLyras(wavPath) && js["format"].toString() != "lyra-iq-1";
    for (const Json &j : js["marks"].toArray()) {
        BandMark m;
        m.centerHz = j["centerHz"].toInt64();
        m.dialHz   = j["dialHz"].toInt64();
        m.mode     = bandModeIndex(j["mode"].toString());
        m.utcMs    = j["utcMs"].toInt64();
        const long long frame = j["frame"].toInt64(-1);
        // In order, from the start: anything else is not to be relied on.
        if (m.centerHz <= 0 || m.centerHz > 0xFFFFFFFFll || m.dialHz < 0 || m.dialHz > 0xFFFFFFFFll || frame < 0 || (marks->empty() ? frame != 0 : uint64_t(frame) <= marks->back().first)) {
            marks->clear();
            break;
        }
        marks->emplace_back(uint64_t(frame), m);
    }
    if (!marks->empty()) return true;
    BandMark m;
    m.centerHz = iqFileCenterHz(wavPath);
    if (m.centerHz <= 0) m.centerHz = auxiCenterHz(wavPath);
    m.utcMs = nameUtcMs(wavPath);
    if (m.centerHz <= 0) return false;
    marks->emplace_back(0, m);
    return true;
}

std::vector<BandFile> listBands(const std::string &dir) {
    std::vector<BandFile> out;
    std::error_code ec;
    for (fs::directory_iterator it(dir, ec), end; !ec && it != end; it.increment(ec)) {
        const std::string path = it->path().string();
        if (it->path().extension() != ".wav" || path.ends_with("_16bit.wav")) continue;
        // A capture that is still running gets its sidecar when it is done.
        std::error_code none;
        if (isLyras(path) && !fs::exists(path + ".json", none)) continue;
        IqWavReader r;
        BandMarks marks;
        bool mirrored = false;
        if (!r.open(path) || !bandRateOk(r.sampleRate()) || r.frames() == 0 ||
            !readBandMarks(path, &marks, &mirrored))
            continue;
        out.push_back({path, marks.front().second, double(r.frames()) / r.sampleRate(), r.sampleRate()});
    }
    std::sort(out.begin(), out.end(), [](const BandFile &a, const BandFile &b) {
        return a.start.utcMs != b.start.utcMs ? a.start.utcMs > b.start.utcMs : a.path > b.path;
    });
    return out;
}

} // namespace lyra::recorder
