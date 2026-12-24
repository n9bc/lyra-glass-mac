// Lyra — the "Mac microphone" TX source.  See MacMicInput.h.

#include "audio/MacMicInput.h"

#include "audio/MicPermission.h"
#include "audio/PortAudioSession.h"

#include <QSettings>
#include <QtGlobal>

#include <portaudio.h>

#include <algorithm>
#include <cmath>

namespace lyra::audio {

namespace {
constexpr auto   kKeyDevice   = "audio/micDeviceName";
constexpr double kRateHz      = 48000.0;   // TXA input rate (= TCI's kTciTxTargetRate)
constexpr std::size_t kRingSamples = 4800; // 100 ms

// The default host API's input devices (Core Audio on macOS).
PaDeviceIndex findInput(const QString &name) {
    if (name.isEmpty()) return Pa_GetDefaultInputDevice();
    const PaHostApiIndex api = Pa_GetDefaultHostApi();
    for (int i = 0, n = Pa_GetDeviceCount(); i < n; ++i) {
        const PaDeviceInfo *di = Pa_GetDeviceInfo(i);
        if (di && di->hostApi == api && di->maxInputChannels > 0
            && QString::fromUtf8(di->name) == name)
            return i;
    }
    return paNoDevice;
}
} // namespace

MacMicInput &MacMicInput::instance() {
    static MacMicInput inst;
    return inst;
}

MacMicInput::MacMicInput() : ring_(kRingSamples, 0.0f) {
    QSettings s;
    const QString key = QString::fromLatin1(kKeyDevice);
    // First run after VAC left: the operator's mic was VAC1's input device.
    if (!s.contains(key)) {
        const QString vacIn = s.value(QStringLiteral("vac1/inputDevice")).toString();
        if (!vacIn.isEmpty()) s.setValue(key, vacIn);
    }
    deviceName_ = s.value(key).toString();
}

QStringList MacMicInput::inputDeviceNames() {
    QStringList names;
    if (initPortAudio() != paNoError) return names;
    const PaHostApiIndex api = Pa_GetDefaultHostApi();
    for (int i = 0, n = Pa_GetDeviceCount(); i < n; ++i) {
        const PaDeviceInfo *di = Pa_GetDeviceInfo(i);
        if (di && di->hostApi == api && di->maxInputChannels > 0)
            names << QString::fromUtf8(di->name);
    }
    return names;
}

void MacMicInput::setDeviceName(const QString &name) {
    if (name == deviceName_) return;
    deviceName_ = name;
    QSettings().setValue(QString::fromLatin1(kKeyDevice), name);
    if (running()) {
        stop();
        start();
    }
}

bool MacMicInput::start() {
    wanted_ = true;
    if (stream_) return true;
    switch (micAccess()) {
    case MicAccess::Granted:
        return openStream();
    case MicAccess::Denied:
        qWarning("[mic] macOS does not allow Lyra Mac Edition to use the microphone; turn it on in "
                 "System Settings > Privacy & Security > Microphone");
        return false;
    case MicAccess::Undetermined:
        if (!asking_) {
            asking_ = true;
            qInfo("[mic] asking macOS for microphone permission");
            requestMicAccess([this](bool granted) {
                asking_ = false;
                qInfo("[mic] microphone permission %s", granted ? "granted" : "refused");
                if (granted && wanted_ && !stream_) openStream();
            });
        }
        return false;
    }
    return false;
}

bool MacMicInput::openStream() {
    if (stream_) return true;
    if (initPortAudio() != paNoError) return false;
    PaDeviceIndex dev = findInput(deviceName_);
    if (dev == paNoDevice && !deviceName_.isEmpty()) {
        qWarning("[mic] '%s' is not connected; using the default input",
                 qPrintable(deviceName_));
        dev = Pa_GetDefaultInputDevice();
    }
    const PaDeviceInfo *di = dev == paNoDevice ? nullptr : Pa_GetDeviceInfo(dev);
    if (!di) {
        qWarning("[mic] no Mac audio input to open");
        return false;
    }
    {
        std::lock_guard<std::mutex> lk(mtx_);
        head_ = size_ = 0;
    }
    PaStreamParameters in{};
    in.device           = dev;
    in.channelCount     = 1;
    in.sampleFormat     = paFloat32;
    in.suggestedLatency = di->defaultLowInputLatency;
    // The callback runs on PortAudio's real-time thread and only touches
    // the ring, so stop() can wait for it in Pa_StopStream.
    auto callback = [](const void *input, void *, unsigned long frames,
                       const PaStreamCallbackTimeInfo *, PaStreamCallbackFlags,
                       void *user) -> int {
        if (input)
            static_cast<MacMicInput *>(user)->push(static_cast<const float *>(input), frames);
        return paContinue;
    };
    PaStream *stream = nullptr;
    PaError err = Pa_OpenStream(&stream, &in, nullptr, kRateHz,
                                paFramesPerBufferUnspecified, paNoFlag, callback, this);
    if (err == paNoError) {
        err = Pa_StartStream(stream);
        if (err != paNoError) Pa_CloseStream(stream);
    }
    if (err != paNoError) {
        qWarning("[mic] '%s' would not open at 48 kHz mono (%s)", di->name,
                 Pa_GetErrorText(err));
        return false;
    }
    stream_ = stream;
    peakRms_.store(0.0f, std::memory_order_relaxed);
    qInfo("[mic] Mac microphone on '%s' at 48 kHz mono", di->name);
    return true;
}

void MacMicInput::stop() {
    wanted_ = false;
    if (!stream_) return;
    Pa_StopStream(stream_);   // returns once the last callback is done
    Pa_CloseStream(stream_);
    stream_ = nullptr;
    // A peak of -inf means the input delivered only silence: unplugged, or
    // macOS denied the microphone (System Settings → Privacy → Microphone).
    const float peak = peakRms_.exchange(0.0f, std::memory_order_relaxed);
    qInfo("[mic] Mac microphone closed (loudest block %.1f dBFS RMS)",
          peak > 0.0f ? 20.0 * std::log10(double(peak)) : -INFINITY);
    rms_.store(0.0f, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lk(mtx_);
    head_ = size_ = 0;
    qInfo("[mic] Mac microphone closed");
}

void MacMicInput::push(const float *mono, unsigned long frames) {
    double sum = 0.0;
    for (unsigned long i = 0; i < frames; ++i) sum += double(mono[i]) * mono[i];
    if (frames > 0) {
        const float rms = float(std::sqrt(sum / double(frames)));
        rms_.store(rms, std::memory_order_relaxed);
        if (rms > peakRms_.load(std::memory_order_relaxed))
            peakRms_.store(rms, std::memory_order_relaxed);   // one writer: this thread
    }

    std::lock_guard<std::mutex> lk(mtx_);
    const std::size_t cap = ring_.size();
    for (unsigned long i = 0; i < frames; ++i) {
        if (size_ == cap) {             // full: drop the oldest sample
            head_ = (head_ + 1) % cap;
            --size_;
        }
        ring_[(head_ + size_) % cap] = mono[i];
        ++size_;
    }
}

void MacMicInput::drainInto(int nsamples, double *buff) {
    if (nsamples <= 0 || buff == nullptr) return;
    std::lock_guard<std::mutex> lk(mtx_);
    const std::size_t cap = ring_.size();
    const int take = int(std::min<std::size_t>(std::size_t(nsamples), size_));
    int i = 0;
    for (; i < take; ++i) {
        const double s = ring_[head_];
        head_ = (head_ + 1) % cap;
        buff[2 * i + 0] = s;   // I
        buff[2 * i + 1] = s;   // Q = I, as for TCI audio
    }
    size_ -= std::size_t(take);
    for (; i < nsamples; ++i) {   // underrun: silence
        buff[2 * i + 0] = 0.0;
        buff[2 * i + 1] = 0.0;
    }
}

} // namespace lyra::audio
