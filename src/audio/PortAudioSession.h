#pragma once
// Lyra — PortAudio process lifecycle.  One Pa_Initialize for the app's
// long-lived audio (the PC speaker stream in WdspEngine), balanced by one
// terminate at quit.  Both are idempotent and main-thread only.  Moved out
// of the deleted VAC layer (wire/Ivac.cpp) on 2026-12-06; the ASIO switch
// it carried was Windows-only and is gone with it.

namespace lyra::audio {

// Pa_Initialize once.  Returns PortAudio's error code (0 = paNoError);
// later calls return 0 without re-initializing.
int  initPortAudio();
// Pa_Terminate if initPortAudio succeeded.  Safe to call more than once.
void terminatePortAudio();
// Re-reads the device list, which PortAudio only takes at initialize, so a
// USB mic or speaker plugged in after launch can be picked.  Every stream of
// ours must be closed first.  False when another holder (the voice keyer's
// LocalClipPlayer mid-playback) keeps PortAudio up: the list is unchanged.
bool rescanPortAudioDevices();

} // namespace lyra::audio
