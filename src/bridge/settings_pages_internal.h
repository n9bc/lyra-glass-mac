// Lyra — the native Settings pages' table, shared by settings_pages.cpp and
// the per-page files (settings_page_*.cpp) that fill it.  Internal: only the
// bridge includes this.

#pragma once

#include "bridge/settings_pages.h"

#include <QString>
#include <QVariant>

#include <functional>
#include <string>
#include <type_traits>
#include <unordered_map>
#include <utility>

namespace lyra::bridge::settings_pages {

struct Entry {
    std::function<QVariant(const Services &)> get;
    // Null for a read-only value.
    std::function<bool(const Services &, const QVariant &)> set;
};

using Action = std::function<QVariant(const Services &, const QVariant &)>;

// Entries "<prefix><name>" whose names are known only at run time (one per
// MCP tool, say).  get answers invalid for a name the family does not hold;
// set is null for a read-only family.
struct Family {
    std::function<QVariant(const Services &, const QString &name)> get;
    std::function<bool(const Services &, const QString &name, const QVariant &)> set;
};

struct Table {
    std::unordered_map<std::string, Entry> entries;
    std::unordered_map<std::string, Action> actions;
    // By prefix ("mcp.tool.").  Asked only when no entry has the exact key.
    std::unordered_map<std::string, Family> families;
};

// "<key>" reads (obj->*get)() and writes (obj->*set)(value) on one of the
// dialog's objects; `ok` rejects a value before it reaches the setter.
template <class O, class G, class S>
void bind(Table &t, const char *key, O *Services::*obj, G get, S set,
          std::function<bool(const std::decay_t<decltype((std::declval<O &>().*get)())> &)> ok = nullptr)
{
    using T = std::decay_t<decltype((std::declval<O &>().*get)())>;
    t.entries[key] = {
        [obj, get](const Services &s) -> QVariant {
            const O *o = s.*obj;
            return o ? QVariant::fromValue((o->*get)()) : QVariant();
        },
        [obj, set, ok](const Services &s, const QVariant &v) -> bool {
            O *o = s.*obj;
            if (!o || !v.canConvert<T>()) return false;
            const T value = v.value<T>();
            if (ok && !ok(value)) return false;
            (o->*set)(value);
            return true;
        }};
}

inline std::function<bool(const int &)> between(int lo, int hi)
{
    return [lo, hi](const int &v) { return v >= lo && v <= hi; };
}

// Each fills its pages' entries and actions; keys are "<page>.<name>".
void registerUtilityPages(Table &t);   // Weather, Apps, Noise, Calibration, Tuner
void registerAudioPage(Table &t);      // Audio
void registerRecordingPage(Table &t);  // Recording
void registerProfilesPage(Table &t);   // Profiles
void registerBackupPage(Table &t);     // Backup & Restore
void registerNetworkPage(Table &t);    // Network (TCI, spots, QRV)
void registerMcpPage(Table &t);        // MCP (the server, its guard, the tool switches)
void registerTxPages(Table &t);        // TX, VOX, CW
void registerPaGainPage(Table &t);     // PA Gain
void registerFiltersPage(Table &t);    // Filters / BCD (J16 OC table, IO board)
void registerHardwarePage(Table &t);   // Hardware (radio list, station, TX safety)
void registerGlassPages(Table &t);     // Lyra Glass only (Transverters, the S-Meter card)

} // namespace lyra::bridge::settings_pages
