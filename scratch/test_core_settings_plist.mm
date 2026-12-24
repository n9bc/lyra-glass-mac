// Plist compatibility of the settings store (ticket 04): what QSettingsStore
// writes, CFPreferences (the backend that replaces QSettings in ticket 06)
// reads under the same key with the same plist type, and the other way
// round.  Runs on a throwaway preferences domain, removed afterwards.
//   build: cmake --build build --target test_core_settings_plist
//   run:   build/test_core_settings_plist   (or ctest -R '^core_settings_plist$')
#include "core/QSettingsStore.h"

#include <QCoreApplication>

#include <CoreFoundation/CoreFoundation.h>

#include <cstdio>
#include <string>

using namespace lyra::core;

static int g_failures = 0;

static void check(const std::string &name, bool ok)
{
    std::printf("  %-70s %s\n", name.c_str(), ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

struct CF {
    CFTypeRef ref = nullptr;
    explicit CF(CFTypeRef r) : ref(r) {}
    ~CF() { if (ref) CFRelease(ref); }
    CF(const CF &) = delete;
    CF &operator=(const CF &) = delete;
};

static CFStringRef str(const std::string &s)
{
    return CFStringCreateWithCString(nullptr, s.c_str(), kCFStringEncodingUTF8);
}

static std::string fromCF(CFStringRef s)
{
    char buf[1024];
    return CFStringGetCString(s, buf, sizeof buf, kCFStringEncodingUTF8) ? buf : "";
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    std::printf("settings store <-> CFPreferences\n");

    QSettingsStore qs("lyra-core-test.invalid", "plist-compat");
    qs.clearAll();
    // The preferences domain is the backing file's name.
    std::string file = qs.fileName();
    const auto slash = file.rfind('/');
    std::string domain = file.substr(slash + 1);
    if (domain.size() > 6 && domain.compare(domain.size() - 6, 6, ".plist") == 0)
        domain.resize(domain.size() - 6);
    check("the store is a plist in ~/Library/Preferences",
          file.find("/Library/Preferences/") != std::string::npos && !domain.empty());
    CF dom(str(domain));
    auto appDomain = static_cast<CFStringRef>(dom.ref);

    qs.setBool("cmp/b", true);
    qs.setInt("cmp/i", 14074000);
    qs.setInt("cmp/big", 10368100000LL);
    qs.setDouble("cmp/d", 0.25);
    qs.setString("cmp/s", "USB");
    qs.setStringList("cmp/l", {"a", "b"});
    qs.setStringList("cmp/empty", {});
    qs.setBytes("cmp/y", Bytes{1, 2, 3});
    qs.setString("cmp/at", "@literal");
    qs.setInt("cmp/deep/er/key", 5);
    qs.sync();
    CFPreferencesAppSynchronize(appDomain);

    auto cf = [&](const char *key) {
        CF k(str(key));
        return CFPreferencesCopyAppValue(static_cast<CFStringRef>(k.ref), appDomain);
    };

    {
        CF v(cf("cmp.b"));
        check("bool: a plist <true/> under cmp.b", v.ref && CFGetTypeID(v.ref) == CFBooleanGetTypeID()
                                                      && CFBooleanGetValue(static_cast<CFBooleanRef>(v.ref)));
    }
    {
        CF v(cf("cmp.i"));
        long long n = 0;
        check("int: a plist <integer> under cmp.i",
              v.ref && CFGetTypeID(v.ref) == CFNumberGetTypeID()
                  && !CFNumberIsFloatType(static_cast<CFNumberRef>(v.ref))
                  && CFNumberGetValue(static_cast<CFNumberRef>(v.ref), kCFNumberLongLongType, &n)
                  && n == 14074000);
    }
    {
        CF v(cf("cmp.big"));
        long long n = 0;
        check("64-bit int: a plist <integer>",
              v.ref && CFGetTypeID(v.ref) == CFNumberGetTypeID()
                  && !CFNumberIsFloatType(static_cast<CFNumberRef>(v.ref))
                  && CFNumberGetValue(static_cast<CFNumberRef>(v.ref), kCFNumberLongLongType, &n)
                  && n == 10368100000LL);
    }
    {
        CF v(cf("cmp.d"));
        double d = 0;
        check("double: a plist <real>",
              v.ref && CFGetTypeID(v.ref) == CFNumberGetTypeID()
                  && CFNumberIsFloatType(static_cast<CFNumberRef>(v.ref))
                  && CFNumberGetValue(static_cast<CFNumberRef>(v.ref), kCFNumberDoubleType, &d)
                  && d == 0.25);
    }
    {
        CF v(cf("cmp.s"));
        check("string: a plist <string>", v.ref && CFGetTypeID(v.ref) == CFStringGetTypeID()
                                             && fromCF(static_cast<CFStringRef>(v.ref)) == "USB");
    }
    {
        CF v(cf("cmp.l"));
        bool ok = v.ref && CFGetTypeID(v.ref) == CFArrayGetTypeID()
                  && CFArrayGetCount(static_cast<CFArrayRef>(v.ref)) == 2;
        if (ok) {
            auto e = CFArrayGetValueAtIndex(static_cast<CFArrayRef>(v.ref), 1);
            ok = CFGetTypeID(e) == CFStringGetTypeID() && fromCF(static_cast<CFStringRef>(e)) == "b";
        }
        check("string list: a plist <array> of <string>", ok);
    }
    {
        CF v(cf("cmp.y"));
        check("bytes: a plist <data>", v.ref && CFGetTypeID(v.ref) == CFDataGetTypeID()
                                          && CFDataGetLength(static_cast<CFDataRef>(v.ref)) == 3);
    }
    {
        CF v(cf("cmp.deep.er.key"));
        check("nested key: every '/' becomes '.'", v.ref && CFGetTypeID(v.ref) == CFNumberGetTypeID());
    }
    // Encodings the CFPreferences backend must keep reading the same way.
    {
        CF v(cf("cmp.at"));
        const std::string s = v.ref && CFGetTypeID(v.ref) == CFStringGetTypeID()
                                  ? fromCF(static_cast<CFStringRef>(v.ref)) : "?";
        std::printf("    note: a string starting with '@' is stored as `%s`\n", s.c_str());
        check("'@' string: stored escaped as @@ (Qt's rule; the CF backend must unescape)",
              s == "@@literal");
    }
    {
        CF v(cf("cmp.empty"));
        std::string what = !v.ref ? "absent"
                           : CFGetTypeID(v.ref) == CFArrayGetTypeID() ? "empty array"
                           : CFGetTypeID(v.ref) == CFStringGetTypeID() ? fromCF(static_cast<CFStringRef>(v.ref))
                           : "other";
        std::printf("    note: an empty string list is stored as `%s`\n", what.c_str());
        check("empty string list: stored as an empty <array> or Qt's @Invalid() marker",
              what == "empty array" || what == "@Invalid()");
        check("empty string list: reads back as an empty list", qs.getStringList("cmp/empty") == StringList{});
    }

    // The other way: written with CFPreferences, read through the store.
    {
        CF k1(str("rev.n")), k2(str("rev.s")), k3(str("rev.r")), k4(str("rev.t"));
        long long n = 59;
        double r = 1.5;
        CF nv(CFNumberCreate(nullptr, kCFNumberLongLongType, &n));
        CF rv(CFNumberCreate(nullptr, kCFNumberDoubleType, &r));
        CF sv(str("LSB"));
        CFPreferencesSetAppValue(static_cast<CFStringRef>(k1.ref), nv.ref, appDomain);
        CFPreferencesSetAppValue(static_cast<CFStringRef>(k2.ref), sv.ref, appDomain);
        CFPreferencesSetAppValue(static_cast<CFStringRef>(k3.ref), rv.ref, appDomain);
        CFPreferencesSetAppValue(static_cast<CFStringRef>(k4.ref), kCFBooleanTrue, appDomain);
        CFPreferencesAppSynchronize(appDomain);
        QSettingsStore again("lyra-core-test.invalid", "plist-compat");
        check("reverse: CF integer reads as int", again.getInt("rev/n") == 59);
        check("reverse: CF string reads as string", again.getString("rev/s") == std::string("LSB"));
        check("reverse: CF real reads as double", again.getDouble("rev/r") == 1.5);
        check("reverse: CF boolean reads as bool", again.getBool("rev/t") == true);
    }

    qs.clearAll();
    qs.removeBackingFile();
    CFPreferencesAppSynchronize(appDomain);

    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
