#pragma once
// Lyra — the "Mac microphone" TX source (mic source token "micpc").
//
// A PortAudio input stream on one of the Mac's audio inputs (a USB mic, a
// headset, the built-in mic) captured mono at the TXA input rate (48 kHz;
// Core Audio converts from the device's own rate).  The cm_main TX pump
// pulls it through the same InboundTCITxAudio seam TCI audio uses: main.cpp
// registers txInboundCb, which drains this input while the mic source is
// "micpc" and the TciTxBridge otherwise.  It replaces the PC-mic half of the
// VAC layer deleted on 2026-12-06; there is no virtual cable any more.
//
// start() / stop() / setDeviceName() are main-thread only.  The capture
// callback and drainInto() meet in a small ring (drop-oldest past ~100 ms),
// so the mic never lags the operator by more than that.

#include <QString>
#include <QStringList>

#include <atomic>
#include <mutex>
#include <vector>

typedef void PaStream;

namespace lyra::audio {

class MacMicInput {
public:
    static MacMicInput &instance();

    // The Mac's audio inputs by name, as PortAudio last enumerated them.
    static QStringList inputDeviceNames();

    // The chosen input by name; empty means the macOS default input.
    // Persisted; a running stream reopens on the new device.
    QString deviceName() const { return deviceName_; }
    void setDeviceName(const QString &name);

    // Opens the stream (no-op when open).  If macOS has not yet answered
    // the microphone permission question, asks and opens once allowed,
    // without blocking.  False, with a log line, when the device will not
    // open or the microphone is not allowed; the TX pump then gets silence.
    bool start();
    void stop();
    bool running() const { return stream_ != nullptr; }
    // start() called and not stopped (the stream may still await permission).
    bool wanted() const { return wanted_; }

    // RMS of the latest captured block, linear 0..1 (VOX).
    float rmsLin() const { return rms_.load(std::memory_order_relaxed); }

    // Drains nsamples complex frames (I = Q = mono) into buff; zero-fills
    // on underrun.  cm_main TX pump thread.
    void drainInto(int nsamples, double *buff);

private:
    MacMicInput();
    void push(const float *mono, unsigned long frames);
    bool openStream();

    PaStream *stream_ = nullptr;
    bool      wanted_ = false;
    bool      asking_ = false;   // a permission request is out
    QString   deviceName_;

    mutable std::mutex mtx_;
    std::vector<float> ring_;     // fixed capacity, circular
    std::size_t        head_ = 0; // next read
    std::size_t        size_ = 0; // queued samples
    std::atomic<float> rms_{0.0f};
    std::atomic<float> peakRms_{0.0f};   // since start(), for the close log
};

} // namespace lyra::audio
