#pragma once
// Lyra — macOS microphone permission (Privacy & Security → Microphone).
//
// Opening a Core Audio input before macOS has answered blocks the calling
// thread while the permission prompt waits for the operator; on the main
// thread that froze Lyra for minutes.  Ask first, asynchronously.

#include <functional>

namespace lyra::audio {

enum class MicAccess { Granted, Denied, Undetermined };

MicAccess micAccess();
// Shows the macOS prompt if needed; `done(granted)` runs on the main queue.
void requestMicAccess(std::function<void(bool granted)> done);

} // namespace lyra::audio
