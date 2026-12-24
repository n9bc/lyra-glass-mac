// Every typed catalog row against a copy of the operator's real settings
// (ticket 04).  At run time the app's preferences domain is exported with
// `defaults export` into a temporary file (never into the repo), read with
// QSettingsStore::fromPlistFile, and every stored key that a catalog row
// (or pattern) claims must decode to that row's type.  Prints keys and
// counts only, never a value.  The temporary file is deleted.
//
// Skipped (exit 77, ctest SKIP_RETURN_CODE) when this machine has no Lyra
// settings (no ~/Library/Preferences/<domain>.plist): nothing to check.
//   domain: LYRA_SETTINGS_DOMAIN, default com.github-com-n8sdr1-lyra-sdr.Lyra-cpp
//   build:  cmake --build build --target test_core_settings_real_plist
//   run:    ctest -R '^core_settings_real_plist$'
#include "core/QSettingsStore.h"
#include "core/Setting.h"
#include "settings_catalog.h"

#include <QCoreApplication>

#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <spawn.h>
#include <string>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

using namespace lyra::core;

static bool decodes(SettingType t, const SettingValue &v)
{
    switch (t) {
    case SettingType::Bool:       return SettingsStore::toBool(v).has_value();
    case SettingType::Int:        return SettingsStore::toInt(v).has_value();
    case SettingType::Double:     return SettingsStore::toDouble(v).has_value();
    case SettingType::String:     return SettingsStore::toString(v).has_value();
    case SettingType::StringList: return SettingsStore::toStringList(v).has_value();
    case SettingType::Bytes:      return SettingsStore::toBytes(v).has_value();
    }
    return false;
}

static const char *typeName(SettingType t)
{
    switch (t) {
    case SettingType::Bool: return "bool";
    case SettingType::Int: return "int";
    case SettingType::Double: return "double";
    case SettingType::String: return "string";
    case SettingType::StringList: return "string list";
    case SettingType::Bytes: return "bytes";
    }
    return "?";
}

// `defaults export <domain> <file>`, argument list only (no shell).
static bool exportDomain(const std::string &domain, const std::string &file)
{
    const char *argv[] = {"/usr/bin/defaults", "export", domain.c_str(), file.c_str(), nullptr};
    pid_t pid = 0;
    if (posix_spawn(&pid, argv[0], nullptr, nullptr, const_cast<char **>(argv), environ) != 0)
        return false;
    int status = 0;
    if (waitpid(pid, &status, 0) < 0)
        return false;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    const char *env = std::getenv("LYRA_SETTINGS_DOMAIN");
    const std::string domain = env ? env : "com.github-com-n8sdr1-lyra-sdr.Lyra-cpp";

    namespace fs = std::filesystem;
    const fs::path dir = fs::temp_directory_path() / ("lyra-real-plist-" + std::to_string(::getpid()));
    fs::create_directories(dir);
    const fs::path file = dir / "settings.plist";

    std::printf("catalog rows vs a copy of %s\n", domain.c_str());
    // `defaults export` succeeds with an empty plist for an unknown domain,
    // so "no settings here" is the domain's own file being absent.  A file
    // that exists but reads as empty is a failure, not a skip.
    const char *home = std::getenv("HOME");
    const fs::path own = fs::path(home ? home : "") / "Library/Preferences" / (domain + ".plist");
    if (!fs::exists(own) || !exportDomain(domain, file.string()) || !fs::exists(file)) {
        std::printf("SKIPPED: no settings to export for %s on this machine\n", domain.c_str());
        fs::remove_all(dir);
        return 77;
    }

    int failures = 0, checked = 0;
    {
        const auto store = QSettingsStore::fromPlistFile(file.string());
        const StringList keys = store->allKeys();
        std::printf("  %zu stored keys, %zu catalog rows\n", keys.size(), Catalog::global().rows().size());
        if (keys.empty()) {
            std::printf("  FAIL: the exported copy reads as empty\n");
            ++failures;
        }
        for (const SettingInfo &row : Catalog::global().rows()) {
            int rowHits = 0;
            for (const std::string &k : keys) {
                if (!row.matches(k))
                    continue;
                ++rowHits;
                ++checked;
                const auto v = store->read(k);
                if (!v || !decodes(row.type, *v)) {
                    std::printf("  FAIL: %s does not decode as %s (row %s)\n",
                                k.c_str(), typeName(row.type), row.key.c_str());
                    ++failures;
                }
            }
            std::printf("  %-40s %-7s %d stored key(s)\n", row.key.c_str(), typeName(row.type), rowHits);
        }
    }
    fs::remove_all(dir);
    std::printf("%s (%d key(s) checked, %d failure%s)\n", failures ? "FAILED" : "OK",
                checked, failures, failures == 1 ? "" : "s");
    return failures ? 1 : 0;
}
