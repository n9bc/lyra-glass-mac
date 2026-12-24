// Offline test for the GEN slot settings on the typed catalog
// (src/genslots_settings.h): per-slot defaults, save / load round trip, the
// optional LNA / Auto fields, RX-port normalisation, forgetting the gain,
// unchanged keys, the values as the operator's plist already holds them
// (freq stored as text), and the rows in the catalog.  Pure: a MemoryStore
// stands in for the plist.
//   build: cmake --build build --target test_genslots_settings
//   run:   build/test_genslots_settings   (or ctest -R '^genslots_settings$')
#include "genslots_settings.h"

#include <cstdio>
#include <string>

using namespace lyra::core;
namespace gen = lyra::ui::gensettings;

static int g_failures = 0;

static void check(const std::string &name, bool ok)
{
    std::printf("  %-70s %s\n", name.c_str(), ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

int main()
{
    std::printf("GEN slot settings\n");
    MemoryStore store;
    Catalog::global().setStore(store);

    const auto s1 = gen::load(1), s2 = gen::load(2), s3 = gen::load(3);
    check("defaults: GEN1 10 MHz AM", s1.freq == 10000000 && s1.mode == "AM" && s1.label.empty());
    check("defaults: GEN2 15 MHz, GEN3 1 MHz", s2.freq == 15000000 && s3.freq == 1000000);
    check("defaults: RF1, LNA and Auto unset", s1.rxPort == 0 && !s1.lnaDb && !s1.autoLna);
    check("defaults: nothing written by a load", store.allKeys().empty());

    gen::SlotValues v;
    v.freq = 5000000;
    v.mode = "USB";
    v.label = "WWV 5";
    v.rxPort = 2;
    v.lnaDb = 12;
    v.autoLna = false;
    gen::save(2, v);
    const auto r = gen::load(2);
    check("round trip: every field", r.freq == 5000000 && r.mode == "USB" && r.label == "WWV 5"
                                         && r.rxPort == 2 && r.lnaDb == 12 && r.autoLna == false);
    check("keys: unchanged gen/<n>/<field>",
          store.contains("gen/2/freq") && store.contains("gen/2/mode") && store.contains("gen/2/label")
              && store.contains("gen/2/rxPort") && store.contains("gen/2/lnaDb")
              && store.contains("gen/2/autoLna"));
    check("keys: other slots untouched", !store.contains("gen/1/freq") && !store.contains("gen/3/freq"));

    gen::SlotValues noGain;
    noGain.freq = 1;
    noGain.mode = "AM";
    gen::save(3, noGain);
    check("optional: unset LNA / Auto are not written",
          !store.contains("gen/3/lnaDb") && !store.contains("gen/3/autoLna"));

    gen::forgetGain(2);
    const auto f = gen::load(2);
    check("forget gain: LNA and Auto unset again", !f.lnaDb && !f.autoLna
                                                       && !store.contains("gen/2/lnaDb"));
    check("forget gain: the rest kept", f.freq == 5000000 && f.rxPort == 2);

    store.setInt("gen/1/rxPort", 1);
    check("rx port: anything but 2 loads as RF1", gen::load(1).rxPort == 0);
    gen::SlotValues odd = gen::load(1);
    odd.rxPort = 5;
    gen::save(1, odd);
    check("rx port: anything but 2 saves as RF1", store.getInt("gen/1/rxPort") == 0);

    // As the operator's plist holds them today: freq as text.
    store.setString("gen/3/freq", "1000000");
    store.setString("gen/3/mode", "AM");
    store.setString("gen/3/label", "MW");
    const auto p = gen::load(3);
    check("existing plist: freq stored as text loads as a number", p.freq == 1000000);
    check("existing plist: label", p.label == "MW");

    const Catalog &cat = Catalog::global();
    const char *rows[] = {"gen/{slot}/freq", "gen/{slot}/mode", "gen/{slot}/label",
                          "gen/{slot}/rxPort", "gen/{slot}/lnaDb", "gen/{slot}/autoLna"};
    bool all = true;
    for (const char *k : rows) {
        const SettingInfo *i = cat.find(k);
        all = all && i && i->placeholders == StringList{"slot"};
    }
    check("catalog: all six GEN rows, placeholder `slot`", all);
    const SettingInfo *fr = cat.find("gen/{slot}/freq");
    check("catalog: freq default varies per slot", fr && !fr->defaultValue);
    const SettingInfo *md = cat.find("gen/{slot}/mode");
    check("catalog: mode default AM", md && md->defaultValue
                                          && std::get<std::string>(*md->defaultValue) == "AM");
    check("catalog: no duplicate rows", cat.duplicates().empty());

    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
