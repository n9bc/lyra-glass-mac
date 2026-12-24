// Lyra — raw RX1 IQ record + playback (DDC0, before any DSP).
//
// Record: the EP6 router sink for DDC0 (main.cpp) hands every IQ block to
// feedRadio() first.  While a capture runs, the block is copied into a
// lock-free SPSC ring; a writer thread drains it into a stereo float32 WAV
// (I = left, Q = right, the stream's own sample rate) and writes a small JSON
// sidecar with the centre frequency.  feedRadio() never blocks or touches
// disk.  A capture stops by itself after its frame limit.  When the float
// file is closed, the writer also saves a 16-bit copy (<name>_16bit.wav)
// for other SDR apps; see writeIqWav16Compat().
//
// Playback: a player thread reads such a WAV (float32 or 16-bit PCM, stereo),
// or another IqSource such as the band history, and paces it to real time into the same sink WdspEngine::feedIq() the radio
// uses.  While playback runs, playbackActive() is true and main.cpp drops the
// radio's DDC0 IQ, so the file owns RX1.
//
// Receive only: nothing here reaches the TX path or the wire.
//
// Qt-free so the unit test (scratch/test_iq_tap.cpp) links it alone.

#pragma once

#include "recorder/IqSource.h"

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <ctime>
#include <functional>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace lyra::recorder {

// Reads an IQ WAV: 2 channels, 32-bit float (format 3) or 16-bit PCM
// (format 1), plain or WAVE_FORMAT_EXTENSIBLE.  Samples come out as
// interleaved doubles in [-1, +1], the same scale the EP6 path delivers.
class IqWavReader : public IqSource {
public:
    bool open(const std::string &path, std::string *err = nullptr);
    void close();
    // Read up to maxFrames frames into out (2 * maxFrames doubles).
    // Returns frames read; 0 at end of data.
    int  read(double *out, int maxFrames) override;
    bool rewind() override { return seek(0); }
    bool seek(uint64_t frame);               // up to frames()

    int      sampleRate() const override { return rate_; }
    bool     ready()      const override { return isOpen(); }
    uint64_t frames()     const { return frames_; }
    bool     isOpen()     const { return fp_ != nullptr; }

    ~IqWavReader() override { close(); }

private:
    std::FILE *fp_ = nullptr;
    int        rate_ = 0;
    int        bits_ = 0;        // 16 or 32
    bool       float_ = false;
    long       dataOffset_ = 0;
    uint64_t   frames_ = 0;
    uint64_t   pos_ = 0;         // frames read so far
    std::vector<uint8_t> raw_;
};

// Centre frequency for an IQ file: the Lyra sidecar (<file>.json,
// "centerHz") first, else a "_<digits>Hz" run in the file name (Lyra and the
// SDR# naming both use it).  0 if neither is found.
int64_t iqFileCenterHz(const std::string &wavPath);

// Writes a 16-bit PCM copy of a float IQ WAV for apps that can't read float
// (dstPath).  The copy is peak-normalised to about -1 dBFS, because the
// radio's IQ often sits near the bottom of the 16-bit range, and carries an
// "auxi" chunk (SpectraVue / HDSDR layout: start + stop time, centre
// frequency, sample rate) so those apps show the right dial frequency.
// startUtc is "YYYY-MM-DDTHH:MM:SSZ".  *gainOut gets the applied scale.
bool writeIqWav16Compat(const std::string &srcFloatPath, const std::string &dstPath,
                        int64_t centerHz, const std::string &startUtc,
                        double *gainOut = nullptr);

// "20261129T020000Z" (compact, for file names) or "2026-11-29T02:00:00Z".
std::string iqUtcStamp(std::time_t t, bool compact);

class WavStreamWriter;

class IqTap {
public:
    static IqTap &instance();

    using Sink = std::function<void(int nFrames, const double *iq)>;
    // wavPath = the float file; compatPath = its 16-bit copy ("" if that
    // copy failed).
    using Done = std::function<void(const std::string &wavPath,
                                    const std::string &compatPath, uint64_t frames,
                                    uint64_t droppedFrames, bool ok)>;

    // ---- record (control thread) ----
    // Starts a capture of maxFrames frames into dir, split into files of
    // segmentFrames each (0 = one file).  Each file is
    // Lyra_IQ_<UTC>_<centerHz>Hz_<rate>sps.wav, its UTC = startTime plus the
    // segment offset, with a .json sidecar and a _16bit.wav copy.  done runs
    // on the writer thread once per finished file.  Returns false if a
    // capture is already running or the first file can't be created.
    bool startRecord(const std::string &dir, int sampleRate, int64_t centerHz,
                     uint64_t maxFrames, uint64_t segmentFrames,
                     std::time_t startTime, Done done);
    void stopRecord();                       // early stop; also flushes + closes
    bool recording() const { return recording_.load(std::memory_order_acquire); }
    // Seconds of IQ taken into the capture so far (any thread).
    double recordedSeconds() const {
        return rate_ > 0 ? double(framesIn_.load(std::memory_order_relaxed)) / rate_ : 0.0;
    }
    // The capture's first file (control thread, after startRecord).
    std::string firstRecordPath() const { return segmentPath(0); }

    // ---- EP6 thread (real-time) ----
    void feedRadio(int nFrames, const double *iq);

    // ---- playback (control thread) ----
    // Plays the source into sink, looping at the end when loop is true.
    // Returns false if playback is already running.
    bool startPlayback(std::shared_ptr<IqSource> source, Sink sink, bool loop);
    void stopPlayback();
    bool playbackActive() const { return playing_.load(std::memory_order_acquire); }
    // Keeps the radio's IQ out of RX1 while a replay is being set up or put
    // away, when nothing plays yet or any more.
    void holdRadio(bool on) { hold_.store(on, std::memory_order_release); }
    // The EP6 sink asks this: whether RX1 is not the radio's now.
    bool radioHeld() const { return playbackActive() || hold_.load(std::memory_order_acquire); }
    // Where playback is in the file (seconds from its start, any thread), and
    // which pass through it (1 = the first; a loop starts the next).
    double playbackSeconds() const {
        const int r = playRate_.load(std::memory_order_relaxed);
        return r > 0 ? double(playPos_.load(std::memory_order_relaxed)) / r : 0.0;
    }
    int playbackPass() const { return playPass_.load(std::memory_order_relaxed); }

    ~IqTap();

private:
    IqTap();
    void writerLoop();
    std::string segmentPath(int index) const;
    void finishSegment(WavStreamWriter &wav, const std::string &path, int index,
                       uint64_t droppedBefore, bool ok);
    void playerLoop();

    // SPSC ring of floats (interleaved I,Q).  Producer = feedRadio,
    // consumer = writer thread.  Sized once, never reallocated.
    std::vector<float>    ring_;
    std::atomic<uint64_t> head_{0};          // samples written (producer)
    std::atomic<uint64_t> tail_{0};          // samples read (consumer)

    std::atomic<bool>     recording_{false}; // producer accepts IQ
    std::atomic<bool>     writerRun_{false};
    std::atomic<uint64_t> framesIn_{0};
    std::atomic<uint64_t> dropped_{0};
    uint64_t              maxFrames_ = 0;
    uint64_t              segFrames_ = 0;
    std::thread           writer_;
    std::string           dir_;
    std::time_t           startTime_ = 0;
    int                   rate_ = 0;
    int64_t               centerHz_ = 0;
    Done                  done_;

    std::atomic<bool>     playing_{false};
    std::atomic<bool>     playerRun_{false};
    std::thread           player_;
    std::atomic<bool>     hold_{false};
    std::shared_ptr<IqSource> source_;
    Sink                  sink_;
    bool                  loop_ = true;
    std::atomic<uint64_t> playPos_{0};       // frames into the file this pass
    std::atomic<int>      playPass_{0};
    std::atomic<int>      playRate_{0};
};

} // namespace lyra::recorder
