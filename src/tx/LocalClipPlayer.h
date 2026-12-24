#pragma once
// Lyra — voice keyer local Review: plays a 48 kHz mono int16 clip on the
// default PC output through PortAudio.  No key, no TX, no injector, so it
// never touches the wire TX ring.  Replaces the QAudioSink + QBuffer pair
// VoiceKeyer used, which took Qt Multimedia off the engine.
//
// Threading: start/stop/finished/progress from the owner's thread; render()
// runs on PortAudio's callback thread once started.  The only state they
// share is the atomic play position.

#include <atomic>
#include <cstdint>
#include <vector>

typedef void PaStream;   // portaudio.h's own typedef

namespace lyra::tx {

class LocalClipPlayer {
public:
    LocalClipPlayer() = default;
    ~LocalClipPlayer();
    LocalClipPlayer(const LocalClipPlayer &) = delete;
    LocalClipPlayer &operator=(const LocalClipPlayer &) = delete;

    // Load a clip and play it on the default output at `rateHz`.  Returns
    // false (and plays nothing) when no output device will open.
    bool start(std::vector<int16_t> pcm, int rateHz = 48000);
    void stop();

    // The clip has played out (or there was nothing to play).
    bool   finished() const;
    // Fraction of the clip handed to the device, 0..1.
    double progress() const;

    // Building blocks of start(), public for the unit test: load the clip
    // without opening a device, then pull frames as the callback would.
    // render copies up to `frames` samples, pads the rest with silence,
    // and returns how many clip samples it copied.
    void          load(std::vector<int16_t> pcm);
    unsigned long render(int16_t *out, unsigned long frames);

private:
    std::vector<int16_t> pcm_;
    std::atomic<size_t>  pos_{0};
    PaStream            *stream_ = nullptr;
    bool                 paInit_ = false;
};

} // namespace lyra::tx
