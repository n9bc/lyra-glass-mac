// Offline test for the typed settings catalog (src/core/Settings*.h,
// src/core/Setting.h):
//  - the store contract, run against both adapters (MemoryStore and
//    QSettingsStore on a throwaway plist domain): typed reads, the
//    conversions both must agree on, remove with children, key listing;
//  - Setting<T> rows: default, set, range clamp on read and write, the
//    changed signal, reset, undecodable values, enumeration in the catalog,
//    duplicate keys;
//  - SettingPattern rows: concrete keys, per-instance defaults, placeholder
//    checks, the changed signal with the key, matching a stored key.
//   build: cmake --build build --target test_core_settings
//   run:   build/test_core_settings   (or ctest -R '^core_settings$')
#include "core/Setting.h"
#include "core/SettingsStore.h"
#include "core/QSettingsStore.h"

#include <QCoreApplication>

#include <algorithm>
#include <cstdio>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

using namespace lyra::core;

static int g_failures = 0;

static void check(const std::string &name, bool ok)
{
    std::printf("  %-70s %s\n", name.c_str(), ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

using Strings = std::vector<std::string>;

// ---- the store contract, for any adapter ---------------------------------

static void storeContract(const std::string &tag, SettingsStore &s)
{
    auto name = [&](const char *what) { return tag + ": " + what; };

    check(name("absent key reads as nothing"),
          !s.contains("t/absent") && !s.getInt("t/absent") && !s.getString("t/absent")
              && !s.getBool("t/absent") && !s.getDouble("t/absent"));

    s.setBool("t/b", true);
    s.setInt("t/i", 14074000);
    s.setDouble("t/d", -2.5);
    s.setString("t/s", "USB");
    s.setStringList("t/l", {"a", "b c"});
    s.setBytes("t/y", Bytes{0x00, 0xff, 0x41});
    check(name("bool round trips"), s.getBool("t/b") == true);
    check(name("int round trips"), s.getInt("t/i") == 14074000);
    check(name("double round trips"), s.getDouble("t/d") == -2.5);
    check(name("string round trips"), s.getString("t/s") == std::string("USB"));
    check(name("string list round trips"), s.getStringList("t/l") == Strings{"a", "b c"});
    check(name("bytes round trip"), s.getBytes("t/y") == Bytes{0x00, 0xff, 0x41});
    check(name("contains a written key"), s.contains("t/i"));

    s.setString("t/at", "@literal");
    check(name("a string starting with @ round trips"), s.getString("t/at") == std::string("@literal"));
    s.setInt("t/big", 10368100000LL);
    check(name("a 64-bit int round trips"), s.getInt("t/big") == 10368100000LL);

    // Conversions every adapter must agree on (what QVariant did for the
    // callers that read with toInt()/toDouble()/toString()).
    s.setString("t/cs", "25");
    s.setDouble("t/cw", 3.0);
    s.setDouble("t/cf", 3.5);
    s.setString("t/ct", "true");
    s.setString("t/cx", "abc");
    check(name("int from a numeric string"), s.getInt("t/cs") == 25);
    check(name("int from a whole double"), s.getInt("t/cw") == 3);
    check(name("no int from a fractional double"), !s.getInt("t/cf"));
    check(name("no int from a non-numeric string"), !s.getInt("t/cx"));
    check(name("double from an int"), s.getDouble("t/i") == 14074000.0);
    check(name("bool from \"true\""), s.getBool("t/ct") == true);
    check(name("bool from an int"), s.getBool("t/i") == true);
    check(name("string from an int"), s.getString("t/i") == std::string("14074000"));
    check(name("string list from one string"), s.getStringList("t/s") == Strings{"USB"});
    check(name("no string from bytes"), !s.getString("t/y"));

    // Groups, listing and removal (QSettings semantics).
    s.setInt("g/1/freq", 1);
    s.setInt("g/1/sub/x", 2);
    s.setInt("g/2/freq", 3);
    s.setInt("g/top", 4);
    check(name("child keys of a group"), s.childKeys("g") == Strings{"top"});
    check(name("child groups of a group"), s.childGroups("g") == (Strings{"1", "2"}));
    check(name("child keys one level down"), s.childKeys("g/1") == Strings{"freq"});
    const Strings all = s.allKeys();
    check(name("all keys lists nested keys"),
          std::find(all.begin(), all.end(), "g/1/sub/x") != all.end());
    s.remove("g/1");
    check(name("remove takes the key's children"), !s.contains("g/1/freq") && !s.contains("g/1/sub/x"));
    check(name("remove leaves siblings"), s.contains("g/2/freq") && s.contains("g/top"));
    s.remove("t/i");
    check(name("remove a single key"), !s.contains("t/i"));
}

// ---- Setting<T> ----------------------------------------------------------

static void settingRows()
{
    MemoryStore store;
    Catalog cat(store);

    Setting<int> drive(cat, "tx/tune_drive_pct", 25, Range<int>{0, 100});
    Setting<std::string> mode(cat, "rx/mode", "USB");
    Setting<bool> lock(cat, "tx/lock", false, {}, SettingFlag::NeverRestored);
    Setting<double> gain(cat, "tx/micGainDb", -3.0, Range<double>{-40.0, 10.0});

    check("row: default while unset", drive.get() == 25 && !drive.isSet());
    drive.set(59);
    check("row: set then get", drive.get() == 59 && drive.isSet());
    check("row: written under its key", store.getInt("tx/tune_drive_pct") == 59);
    drive.set(150);
    check("row: write clamps into the range", store.getInt("tx/tune_drive_pct") == 100);
    store.setInt("tx/tune_drive_pct", -7);
    check("row: read clamps a stored out-of-range value", drive.get() == 0);
    store.setString("tx/tune_drive_pct", "abc");
    check("row: an undecodable value reads as the default", drive.get() == 25);
    gain.set(-60.0);
    check("row: double range clamps", gain.get() == -40.0);

    int fired = 0;
    ScopedConnection c = mode.changed.connect([&] { ++fired; });
    mode.set("LSB");
    check("changed: fires on a change", fired == 1);
    mode.set("LSB");
    check("changed: silent when the value is the same", fired == 1);
    mode.reset();
    check("reset: back to the default, key removed",
          mode.get() == "USB" && !store.contains("rx/mode"));
    check("changed: reset fires when the value changes", fired == 2);
    mode.reset();
    check("changed: reset of an unset row is silent", fired == 2);
    mode.set("USB");
    check("changed: writing the default over unset is silent", fired == 2 && mode.isSet());

    // The catalog lists every row with what tools need.
    const SettingInfo *d = cat.find("tx/tune_drive_pct");
    check("catalog: finds a row by key", d != nullptr);
    if (d) {
        check("catalog: type", d->type == SettingType::Int);
        check("catalog: default", d->defaultValue && std::get<long long>(*d->defaultValue) == 25);
        check("catalog: range", d->lo && d->hi && *d->lo == 0.0 && *d->hi == 100.0);
        check("catalog: not a pattern", d->placeholders.empty());
    }
    const SettingInfo *l = cat.find("tx/lock");
    check("catalog: flags", l && (l->flags & SettingFlag::NeverRestored));
    check("catalog: lists all four rows", cat.rows().size() == 4);
    check("catalog: no duplicates yet", cat.duplicates().empty());
    Setting<int> again(cat, "tx/tune_drive_pct", 30);
    check("catalog: a second row on one key is reported",
          cat.duplicates() == Strings{"tx/tune_drive_pct"});
}

// ---- SettingPattern<T, Placeholders...> ----------------------------------

static void patternRows()
{
    MemoryStore store;
    Catalog cat(store);

    SettingPattern<int, int> freq(cat, "gen/{slot}/freq",
                                  [](int slot) { return slot == 1 ? 10000000 : 15000000; },
                                  Range<int>{0, 2000000000});
    SettingPattern<std::string, std::string, std::string> label(
        cat, "rig/{rig}/band_mem/{band}/label", std::string());

    check("pattern: concrete key", freq.at(2).key() == "gen/2/freq");
    check("pattern: per-instance default", freq.at(1).get() == 10000000 && freq.at(3).get() == 15000000);
    freq.at(1).set(7074000);
    check("pattern: set one instance", store.getInt("gen/1/freq") == 7074000 && freq.at(1).isSet());
    check("pattern: other instances untouched", !freq.at(2).isSet());
    freq.at(1).set(-5);
    check("pattern: range clamps", freq.at(1).get() == 0);
    freq.at(1).reset();
    check("pattern: reset removes the key", !store.contains("gen/1/freq"));

    std::string lastKey;
    ScopedConnection c = label.changed.connect([&](const std::string &k) { lastKey = k; });
    label.at("rig_001", "20m").set("dx");
    check("pattern: changed carries the concrete key",
          lastKey == "rig/rig_001/band_mem/20m/label");
    check("pattern: two placeholders", store.getString("rig/rig_001/band_mem/20m/label") == std::string("dx"));

    bool threw = false;
    try { label.at("a/b", "20m"); } catch (const std::invalid_argument &) { threw = true; }
    check("pattern: a placeholder value with '/' is refused", threw);
    threw = false;
    try { label.at("", "20m"); } catch (const std::invalid_argument &) { threw = true; }
    check("pattern: an empty placeholder value is refused", threw);
    threw = false;
    try { SettingPattern<int, int> bad(cat, "x/{a}/{b}", 0); } catch (const std::invalid_argument &) { threw = true; }
    check("pattern: placeholder count must match the types", threw);

    const SettingInfo *f = cat.find("gen/{slot}/freq");
    check("catalog: lists the pattern", f != nullptr);
    if (f) {
        check("catalog: pattern placeholders", f->placeholders == Strings{"slot"});
        check("catalog: varying default is not a single value", !f->defaultValue);
        Strings parts;
        check("catalog: pattern matches a stored key",
              f->matches("gen/3/freq", &parts) && parts == Strings{"3"});
        check("catalog: pattern rejects other keys",
              !f->matches("gen/3/mode") && !f->matches("gen/3/freq/x") && !f->matches("gen//freq"));
    }
    const SettingInfo *lb = cat.find("rig/{rig}/band_mem/{band}/label");
    check("catalog: fixed default on a pattern", lb && lb->defaultValue
                                                     && std::get<std::string>(*lb->defaultValue).empty());
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    std::printf("lyra::core settings catalog\n");

    MemoryStore mem;
    storeContract("memory", mem);

    {
        QSettingsStore qs("lyra-core-test.invalid", "core-settings");
        qs.clearAll();
        storeContract("qsettings", qs);
        qs.clearAll();
        qs.removeBackingFile();
    }

    settingRows();
    patternRows();
    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
