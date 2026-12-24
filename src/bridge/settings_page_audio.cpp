// Lyra — native Settings entries for the Audio page (SettingsDialog::
// buildAudioTab): the output device, the Mac microphone's input device and
// a rescan for devices plugged in after launch.  VAC1 / VAC2 were deleted (2026-12-06),
// and ASIO is Windows-only.  Same engine calls and the same side effects as
// the classic tab.  The RX/TX filter lows
// are Prefs properties and the voice-keyer values are "voicekeyer:<property>",
// so neither needs an entry here.

#include "bridge/settings_pages_internal.h"

#include "audio/MacMicInput.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "wdsp_engine.h"

#include <QStringList>
#include <QVariantList>

namespace lyra::bridge::settings_pages {

namespace {

using Engine = lyra::dsp::WdspEngine;

// ── Output ────────────────────────────────────────────────────────────────

void registerOutput(Table &t)
{
    t.entries["audio.outputDevices"] = {[](const Services &s) -> QVariant {
        return s.engine ? QVariant(s.engine->audioOutputDevices()) : QVariant();
    }, nullptr};
    t.entries["audio.outputDevice"] = {
        [](const Services &s) -> QVariant {
            return s.engine ? QVariant(s.engine->audioDeviceIndex()) : QVariant();
        },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const int i = v.toInt(&ok);
            if (!s.engine || !ok || i < 0 || i >= s.engine->audioOutputDevices().size())
                return false;
            s.engine->setAudioOutputDevice(i);
            return true;
        }};
    // Re-read the Mac's devices (PortAudio lists them only at start), so a
    // USB speaker or mic plugged in after launch can be picked.  Refused
    // while keyed: it briefly closes the PC output and the Mac mic.
    t.actions["audio.refreshDevices"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.engine) return false;
        if (s.stream && s.stream->moxActive()) return false;
        return s.engine->rescanAudioDevices();
    };
}

// ── Mac microphone (mic source "micpc") ──────────────────────────────────
// Index 0 is the macOS default input; 1..N the inputs by name.

void registerMacMic(Table &t)
{
    t.entries["audio.micDevices"] = {[](const Services &) -> QVariant {
        return QStringList{QStringLiteral("macOS default input")}
               + lyra::audio::MacMicInput::inputDeviceNames();
    }, nullptr};
    t.entries["audio.micDevice"] = {
        [](const Services &) -> QVariant {
            const QString name = lyra::audio::MacMicInput::instance().deviceName();
            if (name.isEmpty()) return 0;
            const int i = int(lyra::audio::MacMicInput::inputDeviceNames().indexOf(name));
            return i < 0 ? 0 : i + 1;
        },
        [](const Services &, const QVariant &v) -> bool {
            bool ok = false;
            const int i = v.toInt(&ok);
            const QStringList names = lyra::audio::MacMicInput::inputDeviceNames();
            if (!ok || i < 0 || i > names.size()) return false;
            lyra::audio::MacMicInput::instance().setDeviceName(i == 0 ? QString() : names[i - 1]);
            return true;
        }};
}

} // namespace

void registerAudioPage(Table &t)
{
    registerOutput(t);
    registerMacMic(t);
}

} // namespace lyra::bridge::settings_pages
