// Lyra — PortAudio process lifecycle.  See PortAudioSession.h.

#include "audio/PortAudioSession.h"

#include <portaudio.h>

namespace lyra::audio {

namespace {
bool g_initialized = false;
}

int initPortAudio()
{
    if (g_initialized) return paNoError;
    const PaError err = Pa_Initialize();
    if (err == paNoError) g_initialized = true;
    return err;
}

void terminatePortAudio()
{
    if (!g_initialized) return;
    Pa_Terminate();
    g_initialized = false;
}

bool rescanPortAudioDevices()
{
    if (!g_initialized) return initPortAudio() == paNoError;
    Pa_Terminate();
    g_initialized = false;
    // Pa_Initialize is reference-counted: if the count did not reach zero,
    // PortAudio is still up and its list was not re-read.
    const bool stillUp = Pa_GetDeviceCount() >= 0;
    initPortAudio();
    return !stillUp && g_initialized;
}

} // namespace lyra::audio
