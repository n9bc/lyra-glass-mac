// Lyra — raw RX1 IQ record + playback (see IqTap.h).

#include "recorder/IqTap.h"
#include "recorder/WavStreamWriter.h"

#include <algorithm>
#include <chrono>
#include <cmath>
#include <ctime>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <regex>
#include <sstream>

namespace lyra::recorder {

namespace {

// 2^21 floats = 8 MB: just over 2 s of headroom at 384 kHz stereo, so a
// writer stall of a couple of seconds loses nothing.
constexpr uint64_t kRingSamples = uint64_t(1) << 21;
constexpr uint64_t kRingMask    = kRingSamples - 1;
constexpr int      kChunkFrames = 4096;          // writer drain chunk
constexpr int      kPlayFrames  = 512;           // player block

uint32_t rd32(const uint8_t *p) {
    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) |
           (uint32_t(p[3]) << 24);
}
uint16_t rd16(const uint8_t *p) { return uint16_t(p[0] | (p[1] << 8)); }

} // namespace

// ---------------------------------------------------------------- reader

bool IqWavReader::open(const std::string &path, std::string *err) {
    close();
    auto fail = [&](const char *why) {
        if (err) *err = why;
        close();
        return false;
    };
    fp_ = std::fopen(path.c_str(), "rb");
    if (!fp_) return fail("can't open file");
    uint8_t hdr[12];
    if (std::fread(hdr, 1, 12, fp_) != 12 || std::memcmp(hdr, "RIFF", 4) != 0 ||
        std::memcmp(hdr + 8, "WAVE", 4) != 0)
        return fail("not a RIFF/WAVE file");

    bool haveFmt = false;
    int channels = 0, fmtTag = 0;
    for (;;) {
        uint8_t ch[8];
        if (std::fread(ch, 1, 8, fp_) != 8) return fail("no data chunk");
        const uint32_t size = rd32(ch + 4);
        if (std::memcmp(ch, "fmt ", 4) == 0) {
            if (size > 65536) return fail("bad fmt chunk");
            std::vector<uint8_t> f(size);
            if (size < 16 || std::fread(f.data(), 1, size, fp_) != size)
                return fail("bad fmt chunk");
            fmtTag   = rd16(f.data());
            channels = rd16(f.data() + 2);
            rate_    = int(rd32(f.data() + 4));
            bits_    = rd16(f.data() + 14);
            if (fmtTag == 0xFFFE && size >= 26)          // EXTENSIBLE: subformat GUID
                fmtTag = rd16(f.data() + 24);
            haveFmt = true;
            if (size & 1) std::fseek(fp_, 1, SEEK_CUR);
        } else if (std::memcmp(ch, "data", 4) == 0) {
            if (!haveFmt) return fail("data before fmt");
            if (channels != 2) return fail("IQ file must have 2 channels (I, Q)");
            if (fmtTag == 3 && bits_ == 32) float_ = true;
            else if (fmtTag == 1 && bits_ == 16) float_ = false;
            else return fail("unsupported sample format (need float32 or int16)");
            if (rate_ <= 0) return fail("bad sample rate");
            dataOffset_ = std::ftell(fp_);
            const uint64_t frameBytes = uint64_t(2) * (bits_ / 8);
            // A writer that died before patching sizes leaves 0 or a huge
            // value: fall back to the bytes actually on disk.
            std::fseek(fp_, 0, SEEK_END);
            const uint64_t onDisk = uint64_t(std::ftell(fp_) - dataOffset_);
            const uint64_t bytes = (size == 0 || size > onDisk) ? onDisk : size;
            frames_ = bytes / frameBytes;
            std::fseek(fp_, dataOffset_, SEEK_SET);
            pos_ = 0;
            return true;
        } else {
            std::fseek(fp_, long(size + (size & 1)), SEEK_CUR);
        }
    }
}

void IqWavReader::close() {
    if (fp_) std::fclose(fp_);
    fp_ = nullptr;
}

bool IqWavReader::seek(uint64_t frame) {
    if (!fp_ || frame > frames_) return false;
    pos_ = frame;
    return std::fseek(fp_, dataOffset_ + long(frame) * 2 * (bits_ / 8), SEEK_SET) == 0;
}

int IqWavReader::read(double *out, int maxFrames) {
    if (!fp_ || maxFrames <= 0 || pos_ >= frames_) return 0;
    const int n = int(std::min<uint64_t>(uint64_t(maxFrames), frames_ - pos_));
    const size_t bytes = size_t(n) * 2 * (bits_ / 8);
    raw_.resize(bytes);
    const size_t got = std::fread(raw_.data(), 1, bytes, fp_);
    const int frames = int(got / (2 * (bits_ / 8)));
    const uint8_t *p = raw_.data();
    for (int i = 0; i < 2 * frames; ++i) {
        if (float_) {
            const uint32_t u = rd32(p + 4 * i);
            float f;
            std::memcpy(&f, &u, 4);
            out[i] = double(f);
        } else {
            out[i] = double(int16_t(rd16(p + 2 * i))) / 32768.0;
        }
    }
    pos_ += uint64_t(frames);
    return frames;
}

// A radio frequency, or 0: the file may be from anywhere, and a number too
// long for the type must not throw.
static int64_t centreFrom(const std::string &digits) {
    const long long hz = std::strtoll(digits.c_str(), nullptr, 10);   // saturates
    return hz > 0 && hz <= 0xFFFFFFFFll ? hz : 0;
}

int64_t iqFileCenterHz(const std::string &wavPath) {
    {
        std::ifstream js(wavPath + ".json");
        if (js) {
            std::stringstream ss;
            ss << js.rdbuf();
            std::smatch m;
            const std::string s = ss.str();
            if (std::regex_search(s, m, std::regex("\"centerHz\"\\s*:\\s*([0-9]+)")))
                return centreFrom(m[1].str());
        }
    }
    const auto slash = wavPath.find_last_of('/');
    const std::string name = slash == std::string::npos ? wavPath : wavPath.substr(slash + 1);
    std::smatch m;
    if (std::regex_search(name, m, std::regex("_([0-9]{4,})Hz")))
        return centreFrom(m[1].str());
    return 0;
}

// ---------------------------------------------------------------- 16-bit copy

namespace {

void put16(std::vector<uint8_t> &b, uint32_t v) {
    b.push_back(uint8_t(v)); b.push_back(uint8_t(v >> 8));
}
void put32(std::vector<uint8_t> &b, uint32_t v) {
    put16(b, v & 0xFFFF); put16(b, v >> 16);
}
void putTag(std::vector<uint8_t> &b, const char *t) { b.insert(b.end(), t, t + 4); }

// Windows SYSTEMTIME, the layout the auxi chunk stores.
void putSystemTime(std::vector<uint8_t> &b, std::time_t t) {
    std::tm tm{};
    gmtime_r(&t, &tm);
    put16(b, uint32_t(tm.tm_year + 1900));
    put16(b, uint32_t(tm.tm_mon + 1));
    put16(b, uint32_t(tm.tm_wday));
    put16(b, uint32_t(tm.tm_mday));
    put16(b, uint32_t(tm.tm_hour));
    put16(b, uint32_t(tm.tm_min));
    put16(b, uint32_t(tm.tm_sec));
    put16(b, 0);                                  // milliseconds
}

std::time_t parseUtc(const std::string &s) {
    std::tm tm{};
    if (std::sscanf(s.c_str(), "%d-%d-%dT%d:%d:%d", &tm.tm_year, &tm.tm_mon,
                    &tm.tm_mday, &tm.tm_hour, &tm.tm_min, &tm.tm_sec) != 6)
        return std::time(nullptr);
    tm.tm_year -= 1900;
    tm.tm_mon -= 1;
    return timegm(&tm);
}

} // namespace

bool writeIqWav16Compat(const std::string &srcFloatPath, const std::string &dstPath,
                        int64_t centerHz, const std::string &startUtc,
                        double *gainOut) {
    IqWavReader in;
    if (!in.open(srcFloatPath)) return false;
    const int rate = in.sampleRate();
    const uint64_t frames = in.frames();
    if (frames > (0xFFFFFFF0ull - 200) / 4) return false;   // RIFF 4 GB limit

    // Pass 1: peak, so the copy uses the whole 16-bit range.
    std::vector<double> buf(size_t(2 * kChunkFrames));
    double peak = 0.0;
    for (int n; (n = in.read(buf.data(), kChunkFrames)) > 0;)
        for (int i = 0; i < 2 * n; ++i) peak = std::max(peak, std::fabs(buf[size_t(i)]));
    const double gain = peak > 0.0 ? 0.891 / peak : 1.0;     // -1 dBFS
    if (gainOut) *gainOut = gain;

    const uint32_t dataBytes = uint32_t(frames * 4);
    constexpr uint32_t kAuxiBytes = 2 * 16 + 9 * 4;          // 2 SYSTEMTIME + 9 DWORD
    std::vector<uint8_t> h;
    putTag(h, "RIFF");
    put32(h, 4 + (8 + 16) + (8 + kAuxiBytes) + (8 + dataBytes));
    putTag(h, "WAVE");
    putTag(h, "fmt ");
    put32(h, 16);
    put16(h, 1);                                  // PCM
    put16(h, 2);                                  // I, Q
    put32(h, uint32_t(rate));
    put32(h, uint32_t(rate) * 4);                 // byte rate
    put16(h, 4);                                  // block align
    put16(h, 16);                                 // bits
    putTag(h, "auxi");
    put32(h, kAuxiBytes);
    const std::time_t t0 = parseUtc(startUtc);
    putSystemTime(h, t0);
    putSystemTime(h, t0 + std::time_t(rate ? frames / uint64_t(rate) : 0));
    put32(h, uint32_t(centerHz));                 // CenterFreq
    put32(h, uint32_t(rate));                     // ADFrequency (sample rate)
    put32(h, 0);                                  // IFFrequency
    put32(h, 0);                                  // Bandwidth (0 = full)
    put32(h, 0);                                  // IQOffset
    for (int i = 0; i < 4; ++i) put32(h, 0);      // Unused2..5
    putTag(h, "data");
    put32(h, dataBytes);

    std::FILE *out = std::fopen(dstPath.c_str(), "wb");
    if (!out) return false;
    bool ok = std::fwrite(h.data(), 1, h.size(), out) == h.size();

    // Pass 2: scale, round, clamp.
    in.rewind();
    std::vector<uint8_t> pcm;
    for (int n; ok && (n = in.read(buf.data(), kChunkFrames)) > 0;) {
        pcm.clear();
        for (int i = 0; i < 2 * n; ++i) {
            const double v = std::clamp(std::lround(buf[size_t(i)] * gain * 32767.0),
                                        -32768L, 32767L);
            put16(pcm, uint32_t(uint16_t(int16_t(v))));
        }
        ok = std::fwrite(pcm.data(), 1, pcm.size(), out) == pcm.size();
    }
    if (std::fclose(out) != 0) ok = false;
    if (!ok) std::remove(dstPath.c_str());
    return ok;
}

// ---------------------------------------------------------------- tap

IqTap &IqTap::instance() {
    static IqTap tap;
    return tap;
}

IqTap::IqTap() : ring_(kRingSamples, 0.0f) {}

IqTap::~IqTap() {
    stopRecord();
    stopPlayback();
}

std::string iqUtcStamp(std::time_t t, bool compact) {
    std::tm tm{};
    gmtime_r(&t, &tm);
    char b[32];
    std::strftime(b, sizeof b, compact ? "%Y%m%dT%H%M%SZ" : "%Y-%m-%dT%H:%M:%SZ", &tm);
    return b;
}

bool IqTap::startRecord(const std::string &dir, int sampleRate, int64_t centerHz,
                        uint64_t maxFrames, uint64_t segmentFrames,
                        std::time_t startTime, Done done) {
    if (recording_.load(std::memory_order_acquire) || writerRun_.load())
        return false;
    if (writer_.joinable()) writer_.join();      // a capture that ended by itself
    if (sampleRate <= 0 || maxFrames == 0) return false;
    dir_       = dir;
    startTime_ = startTime;
    rate_      = sampleRate;
    centerHz_  = centerHz;
    maxFrames_ = maxFrames;
    segFrames_ = (segmentFrames == 0 || segmentFrames > maxFrames) ? maxFrames : segmentFrames;
    done_      = std::move(done);
    {
        std::ofstream probe(segmentPath(0), std::ios::binary | std::ios::app);
        if (!probe) return false;
    }
    head_.store(0);
    tail_.store(0);
    framesIn_.store(0);
    dropped_.store(0);
    writerRun_.store(true);
    writer_ = std::thread([this] { writerLoop(); });
    recording_.store(true, std::memory_order_release);
    return true;
}

std::string IqTap::segmentPath(int index) const {
    const std::time_t t = startTime_ + std::time_t(uint64_t(index) * segFrames_ / uint64_t(rate_));
    // A split capture numbers its files (_p01, _p02 ...) so they stay
    // distinct and in order even when two start in the same second.
    char part[16] = "";
    if (segFrames_ < maxFrames_) std::snprintf(part, sizeof part, "_p%02d", index + 1);
    return dir_ + "/Lyra_IQ_" + iqUtcStamp(t, true) + "_" + std::to_string(centerHz_) +
           "Hz_" + std::to_string(rate_) + "sps" + part + ".wav";
}

void IqTap::stopRecord() {
    recording_.store(false, std::memory_order_release);
    if (writer_.joinable()) writer_.join();
}

void IqTap::feedRadio(int nFrames, const double *iq) {
    if (!recording_.load(std::memory_order_acquire) || nFrames <= 0 || !iq)
        return;
    const uint64_t have = framesIn_.load(std::memory_order_relaxed);
    const uint64_t want = std::min<uint64_t>(uint64_t(nFrames), maxFrames_ - have);
    const uint64_t head = head_.load(std::memory_order_relaxed);
    const uint64_t tail = tail_.load(std::memory_order_acquire);
    const uint64_t room = (kRingSamples - (head - tail)) / 2;
    const uint64_t n = std::min(want, room);
    for (uint64_t i = 0; i < 2 * n; ++i)
        ring_[(head + i) & kRingMask] = float(iq[i]);
    head_.store(head + 2 * n, std::memory_order_release);
    if (n < want) dropped_.fetch_add(want - n, std::memory_order_relaxed);
    framesIn_.store(have + want, std::memory_order_relaxed);
    if (have + want >= maxFrames_)
        recording_.store(false, std::memory_order_release);   // limit reached
}

void IqTap::finishSegment(WavStreamWriter &wav, const std::string &path, int index,
                          uint64_t droppedBefore, bool ok) {
    const uint64_t frames = wav.frames();
    if (!wav.close()) ok = false;
    const uint64_t dropped = dropped_.load() - droppedBefore;
    const std::time_t t = startTime_ + std::time_t(uint64_t(index) * segFrames_ / uint64_t(rate_));
    const std::string utc = iqUtcStamp(t, false);

    // 16-bit copy with an auxi chunk, for SDR apps that can't read float.
    std::string compat = path;
    if (compat.size() > 4 && compat.compare(compat.size() - 4, 4, ".wav") == 0)
        compat.resize(compat.size() - 4);
    compat += "_16bit.wav";
    double compatGain = 0.0;
    if (!ok || frames == 0 ||
        !writeIqWav16Compat(path, compat, centerHz_, utc, &compatGain))
        compat.clear();
    const auto slash = compat.find_last_of('/');
    const std::string compatName =
        slash == std::string::npos ? compat : compat.substr(slash + 1);

    std::ofstream js(path + ".json", std::ios::trunc);
    js << "{\n"
       << "  \"format\": \"lyra-iq-1\",\n"
       << "  \"centerHz\": " << centerHz_ << ",\n"
       << "  \"sampleRate\": " << rate_ << ",\n"
       << "  \"channels\": \"I=left, Q=right\",\n"
       << "  \"sampleFormat\": \"float32\",\n"
       << "  \"source\": \"RX1 DDC0 raw IQ, before DSP\",\n"
       << "  \"startUtc\": \"" << utc << "\",\n"
       << "  \"segment\": " << (index + 1) << ",\n"
       << "  \"frames\": " << frames << ",\n"
       << "  \"seconds\": " << (rate_ ? double(frames) / rate_ : 0.0) << ",\n"
       << "  \"droppedFrames\": " << dropped << ",\n"
       << "  \"compatFile\": \"" << compatName << "\",\n"
       << "  \"compatFormat\": \"int16 PCM + auxi chunk, peak-normalised\",\n"
       << "  \"compatGain\": " << compatGain << "\n"
       << "}\n";
    if (!js) ok = false;
    js.close();
    if (done_) done_(path, compat, frames, dropped, ok);
}

void IqTap::writerLoop() {
    WavStreamWriter wav;
    int index = 0;
    std::string path = segmentPath(0);
    bool ok = wav.open(path, 2, rate_);
    uint64_t droppedBefore = 0;
    uint64_t written = 0;                         // frames over all segments
    std::vector<float> chunk(size_t(2 * kChunkFrames));
    for (;;) {
        const bool more = recording_.load(std::memory_order_acquire);
        // Drain everything the producer has published, rolling to the next
        // file exactly at each segment boundary (no gap, no overlap).
        for (;;) {
            const uint64_t tail = tail_.load(std::memory_order_relaxed);
            const uint64_t head = head_.load(std::memory_order_acquire);
            const uint64_t segLeft = segFrames_ - (written % segFrames_);
            const uint64_t frames = std::min<uint64_t>(
                std::min<uint64_t>((head - tail) / 2, chunk.size() / 2), segLeft);
            if (frames == 0) break;
            for (uint64_t i = 0; i < 2 * frames; ++i)
                chunk[size_t(i)] = ring_[(tail + i) & kRingMask];
            tail_.store(tail + 2 * frames, std::memory_order_release);
            if (ok) ok = wav.write(chunk.data(), int(frames));
            written += frames;
            if (written % segFrames_ == 0 && written < maxFrames_) {
                finishSegment(wav, path, index, droppedBefore, ok);
                droppedBefore = dropped_.load();
                path = segmentPath(++index);
                ok = wav.open(path, 2, rate_);
            }
        }
        if (!more) break;
        std::this_thread::sleep_for(std::chrono::milliseconds(20));
    }
    finishSegment(wav, path, index, droppedBefore, ok);
    writerRun_.store(false);
}

bool IqTap::startPlayback(std::shared_ptr<IqSource> source, Sink sink, bool loop) {
    if (playerRun_.load() || !source || !source->ready() || !sink) return false;
    if (player_.joinable()) player_.join();
    source_ = std::move(source);
    sink_   = std::move(sink);
    loop_   = loop;
    playPos_.store(0);
    playPass_.store(1);
    playRate_.store(source_->sampleRate());
    playerRun_.store(true);
    playing_.store(true, std::memory_order_release);
    player_ = std::thread([this] { playerLoop(); });
    return true;
}

void IqTap::stopPlayback() {
    playerRun_.store(false);
    if (player_.joinable()) player_.join();
    source_.reset();
    playing_.store(false, std::memory_order_release);
}

void IqTap::playerLoop() {
    using clock = std::chrono::steady_clock;
    std::vector<double> buf(size_t(2 * kPlayFrames));
    const double rate = double(source_->sampleRate());
    const auto t0 = clock::now();
    uint64_t sent = 0;
    while (playerRun_.load()) {
        int n = source_->read(buf.data(), kPlayFrames);
        if (n == 0) {
            if (!loop_ || !source_->rewind()) break;
            playPos_.store(0, std::memory_order_relaxed);
            playPass_.fetch_add(1, std::memory_order_relaxed);
            n = source_->read(buf.data(), kPlayFrames);
            if (n == 0) break;
        }
        sink_(n, buf.data());
        sent += uint64_t(n);
        playPos_.fetch_add(uint64_t(n), std::memory_order_relaxed);
        // Pace to the file's own rate against a fixed start, so sleep
        // jitter never accumulates.
        std::this_thread::sleep_until(
            t0 + std::chrono::duration_cast<clock::duration>(
                     std::chrono::duration<double>(double(sent) / rate)));
    }
    playing_.store(false, std::memory_order_release);
    playerRun_.store(false);
}

} // namespace lyra::recorder
