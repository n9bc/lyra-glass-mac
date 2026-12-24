// Lyra — the engine host's quit order: the stop steps EngineHost::stop()
// runs, in this order (a step runs only if its start ran).  It is explicit,
// not the reverse of start.  Each step and why it sits where it does:
//
//   host-services  the host's services (EngineHost::shutdownServices) and the
//                  stream's TX callbacks, cleared while the stream is open.
//   stream         stream->close(): joins the RX loop and EP6 threads, so no
//                  IQ or mic callback runs into what follows.
//   mic-source     the EP6 mic source; its dtor clears the EP6 mic sink,
//                  which needs the EP6 thread stopped.
//   cmaster        destroy_cmaster(): stops the cm pump threads and frees the
//                  router, after the stream (no in-flight dispatch).
//   xmtr           destroy_xmtr(): frees pcm->xmtr only now that no
//                  xcmaster() runs on a cm thread.
//   wdsp-engine    WdspEngine::shutdown(): closes RX1/RX2 and the audio
//                  mixer the cm thread mixed TX monitor audio into.
//   pc-audio       the Mac mic input and Pa_Terminate, last: the speaker
//                  stream uses PortAudio.
//
// scratch/test_lifecycle.cpp checks this list against the required order.

#pragma once

#include <array>
#include <string_view>

namespace lyra::engine {

inline constexpr std::array<std::string_view, 7> kQuitOrder = {
    "host-services", "stream", "mic-source", "cmaster", "xmtr",
    "wdsp-engine", "pc-audio",
};

} // namespace lyra::engine
