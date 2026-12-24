// Lyra — voice keyer local Review player.  See LocalClipPlayer.h.

#include "tx/LocalClipPlayer.h"

#include <portaudio.h>

#include <algorithm>
#include <cstring>

namespace lyra::tx {

LocalClipPlayer::~LocalClipPlayer() { stop(); }

void LocalClipPlayer::load(std::vector<int16_t> pcm)
{
    pcm_ = std::move(pcm);
    pos_.store(0, std::memory_order_relaxed);
}

unsigned long LocalClipPlayer::render(int16_t *out, unsigned long frames)
{
    const size_t pos = pos_.load(std::memory_order_relaxed);
    const size_t n = std::min<size_t>(frames, pcm_.size() - pos);
    if (n > 0) std::memcpy(out, pcm_.data() + pos, n * sizeof(int16_t));
    if (n < frames) std::memset(out + n, 0, (frames - n) * sizeof(int16_t));
    pos_.store(pos + n, std::memory_order_release);
    return static_cast<unsigned long>(n);
}

bool LocalClipPlayer::finished() const
{
    return pos_.load(std::memory_order_acquire) >= pcm_.size();
}

double LocalClipPlayer::progress() const
{
    if (pcm_.empty()) return 1.0;
    return static_cast<double>(pos_.load(std::memory_order_acquire))
           / static_cast<double>(pcm_.size());
}

bool LocalClipPlayer::start(std::vector<int16_t> pcm, int rateHz)
{
    stop();
    load(std::move(pcm));
    if (pcm_.empty()) return false;

    // Pa_Initialize is reference-counted; stop() balances it.
    if (Pa_Initialize() != paNoError) return false;
    paInit_ = true;

    const PaDeviceIndex dev = Pa_GetDefaultOutputDevice();
    const PaDeviceInfo *di = dev == paNoDevice ? nullptr : Pa_GetDeviceInfo(dev);
    if (!di) { stop(); return false; }

    PaStreamParameters out{};
    out.device           = dev;
    out.channelCount     = 1;
    out.sampleFormat     = paInt16;
    out.suggestedLatency = di->defaultHighOutputLatency;   // playback, not live

    auto callback = [](const void *, void *output, unsigned long frames,
                       const PaStreamCallbackTimeInfo *, PaStreamCallbackFlags,
                       void *user) -> int {
        auto *self = static_cast<LocalClipPlayer *>(user);
        self->render(static_cast<int16_t *>(output), frames);
        return self->finished() ? paComplete : paContinue;
    };
    PaError err = Pa_OpenStream(&stream_, nullptr, &out, rateHz,
                                paFramesPerBufferUnspecified, paNoFlag,
                                callback, this);
    if (err == paNoError) err = Pa_StartStream(stream_);
    if (err != paNoError) { stop(); return false; }
    return true;
}

void LocalClipPlayer::stop()
{
    if (stream_) {
        Pa_StopStream(stream_);    // returns once the last callback is done
        Pa_CloseStream(stream_);
        stream_ = nullptr;
    }
    if (paInit_) {
        Pa_Terminate();
        paInit_ = false;
    }
}

} // namespace lyra::tx
