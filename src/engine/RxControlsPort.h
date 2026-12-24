// Lyra — the real RxControls::Port over the engine objects (see RxControls.h).
//
// Kept apart from RxControls.cpp so the unit test links only the logic.

#pragma once

#include "engine/RxControls.h"

#include <memory>

class QObject;

namespace lyra::ipc { class HL2Stream; }
namespace lyra::dsp { class WdspEngine; }
namespace lyra::ui { class Prefs; class GenSlots; class BandMemory; }

namespace lyra::engine {

// context owns the Prefs watch's connection (the host).  bandMemory may be
// null: the host does not own it until 1a.3b.
std::unique_ptr<RxControls::Port> makeEngineRxPort(QObject *context,
                                                   lyra::ipc::HL2Stream *stream,
                                                   lyra::dsp::WdspEngine *engine,
                                                   lyra::ui::Prefs *prefs,
                                                   lyra::ui::GenSlots *gen,
                                                   lyra::ui::BandMemory *bandMemory);

} // namespace lyra::engine
