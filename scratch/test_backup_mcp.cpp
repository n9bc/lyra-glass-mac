// Offline test for the MCP server's keys in Backup & Restore (src/backup.h)
// and in profiles: mcp/token, mcp/allow_transmit and mcp/enabled are never
// exported or restored; every other mcp/ key is the "MCP server" section;
// saving and loading a profile leaves every mcp/ key alone.  Settings go to
// a temporary folder.
//   build: cmake --build build --target test_backup_mcp
//   run:   build/test_backup_mcp   (or ctest -R '^backup_mcp$')
#include "backup.h"
#include "profile/ProfileManager.h"
#include "profile/ProfileStore.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTemporaryDir>

#include <cstdio>

static int g_failures = 0;

static void check(const char *name, bool ok, const QString &detail = QString())
{
    std::printf("  %-60s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    if (!detail.isEmpty()) std::printf("    %s\n", qUtf8Printable(detail));
}

namespace {

const QStringList kNeverRestored = {QStringLiteral("mcp/token"), QStringLiteral("mcp/allow_transmit"),
                                    QStringLiteral("mcp/enabled")};

void setLiveMcp(const QString &token, bool allowTransmit, bool enabled, int port, bool setBandOn)
{
    QSettings s;
    s.setValue(QStringLiteral("mcp/token"), token);
    s.setValue(QStringLiteral("mcp/allow_transmit"), allowTransmit);
    s.setValue(QStringLiteral("mcp/enabled"), enabled);
    s.setValue(QStringLiteral("mcp/port"), port);
    s.setValue(QStringLiteral("mcp/allow_control"), true);
    s.setValue(QStringLiteral("mcp/tx_max_seconds"), 30);
    s.setValue(QStringLiteral("mcp/tx_max_drive_pct"), 25);
    s.setValue(QStringLiteral("mcp/tools/set_band"), setBandOn);
    s.sync();
}

QMap<QString, QVariant> liveMcp()
{
    QSettings s;
    QMap<QString, QVariant> out;
    for (const QString &k : s.allKeys())
        if (k.startsWith(QLatin1String("mcp/"))) out.insert(k, s.value(k));
    return out;
}

}  // namespace

int main(int argc, char **argv)
{
    QTemporaryDir tmp;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QCoreApplication app(argc, argv);
    QCoreApplication::setOrganizationName(QStringLiteral("LyraTest"));
    QCoreApplication::setApplicationName(QStringLiteral("test_backup_mcp"));
    using namespace lyra::backup;

    std::printf("sections\n");
    {
        bool never = true;
        for (const QString &k : kNeverRestored) never = never && isMachineSpecificKey(k) && sectionForKey(k).isEmpty();
        check("token, allow_transmit and enabled never travel", never);
        check("the other mcp/ keys are the MCP server section",
              sectionForKey(QStringLiteral("mcp/port")) == QLatin1String("mcp")
                  && sectionForKey(QStringLiteral("mcp/allow_control")) == QLatin1String("mcp")
                  && sectionForKey(QStringLiteral("mcp/tx_max_seconds")) == QLatin1String("mcp")
                  && sectionForKey(QStringLiteral("mcp/tx_max_drive_pct")) == QLatin1String("mcp")
                  && sectionForKey(QStringLiteral("mcp/tools/set_band")) == QLatin1String("mcp"));
        bool listed = false;
        for (const Section &s : sections())
            if (s.id == QLatin1String("mcp")) listed = s.label == QLatin1String("MCP server") && !s.layout;
        check("the checklist offers \"MCP server\"", listed);
        check("a key like mcp/tokenizer is not caught by the token rule",
              sectionForKey(QStringLiteral("mcp/tokenizer")) == QLatin1String("mcp"));
    }

    const QString file = tmp.filePath(QStringLiteral("backup.ini"));
    std::printf("export\n");
    {
        setLiveMcp(QStringLiteral("secret-token"), true, true, 47811, false);
        check("export succeeds", exportToFile(file, QStringLiteral("test")));
        QSettings f(file, QSettings::IniFormat);
        bool none = true;
        for (const QString &k : kNeverRestored) none = none && !f.contains(k);
        check("the file has no token, allow_transmit or enabled", none, f.allKeys().join(QLatin1Char(' ')));
        check("... but has the port and the tool switches",
              f.value(QStringLiteral("mcp/port")).toInt() == 47811
                  && f.contains(QStringLiteral("mcp/tools/set_band"))
                  && !f.value(QStringLiteral("mcp/tools/set_band")).toBool());
        check("the file offers the MCP server section", sectionsPresentInFile(file).contains(QStringLiteral("mcp")));
    }

    std::printf("settings at their defaults\n");
    {
        // The running server's settings, as EngineHost installs them: the
        // time limit and a tool switch sit at their defaults, so QSettings
        // never held them.  A stray token here must still be left out.
        QSettings().remove(QStringLiteral("mcp/tx_max_seconds"));
        QSettings().remove(QStringLiteral("mcp/tools/get_state"));
        setExportExtras([] {
            return QVariantMap{{QStringLiteral("mcp/tx_max_seconds"), 30},
                               {QStringLiteral("mcp/tools/get_state"), true},
                               {QStringLiteral("mcp/token"), QStringLiteral("never")}};
        });
        const QString withDefaults = tmp.filePath(QStringLiteral("defaults.ini"));
        check("export succeeds", exportToFile(withDefaults, QStringLiteral("defaults")));
        QSettings f(withDefaults, QSettings::IniFormat);
        check("the file carries settings still at their defaults",
              f.value(QStringLiteral("mcp/tx_max_seconds")).toInt() == 30
                  && f.value(QStringLiteral("mcp/tools/get_state")).toBool());
        check("... and still no token", f.value(QStringLiteral("mcp/token")).toString() != QLatin1String("never"));
        // Restoring it puts the default back over a changed value.
        QSettings().setValue(QStringLiteral("mcp/tx_max_seconds"), 20);
        restoreFromFile(withDefaults, {QStringLiteral("mcp")});
        check("restoring it puts a changed time limit back to 30",
              QSettings().value(QStringLiteral("mcp/tx_max_seconds")).toInt() == 30);
        setExportExtras(nullptr);
    }

    std::printf("restore\n");
    {
        // An older backup, made before these rules, carries all of them.
        const QString old = tmp.filePath(QStringLiteral("old.ini"));
        {
            QSettings f(old, QSettings::IniFormat);
            f.setValue(QStringLiteral("mcp/token"), QStringLiteral("old-token"));
            f.setValue(QStringLiteral("mcp/allow_transmit"), true);
            f.setValue(QStringLiteral("mcp/enabled"), true);
            f.setValue(QStringLiteral("mcp/port"), 50000);
            f.setValue(QStringLiteral("mcp/tools/set_band"), false);
            f.setValue(QStringLiteral("tx/driveLevel"), 10);
            f.sync();
        }
        setLiveMcp(QStringLiteral("live-token"), false, false, 47810, true);
        restoreFromFile(old, {QStringLiteral("tx")});
        check("without the MCP section ticked, no mcp/ key changes",
              liveMcp().value(QStringLiteral("mcp/port")).toInt() == 47810
                  && liveMcp().value(QStringLiteral("mcp/tools/set_band")).toBool());
        restoreFromFile(old, {QStringLiteral("mcp"), advancedId()});
        const auto live = liveMcp();
        check("with it ticked, the port and tool switches come back",
              live.value(QStringLiteral("mcp/port")).toInt() == 50000
                  && !live.value(QStringLiteral("mcp/tools/set_band")).toBool());
        check("an older backup without the time limit leaves it as it is",
              live.value(QStringLiteral("mcp/tx_max_seconds")).toInt() == 30);
        check("... but never the token, allow_transmit or enabled",
              live.value(QStringLiteral("mcp/token")).toString() == QLatin1String("live-token")
                  && !live.value(QStringLiteral("mcp/allow_transmit")).toBool()
                  && !live.value(QStringLiteral("mcp/enabled")).toBool());
    }

    std::printf("profiles\n");
    {
        setLiveMcp(QStringLiteral("live-token"), true, true, 47812, false);
        const auto before = liveMcp();
        QSettings settings;
        lyra::profile::ProfileBindings b;
        b.capture = [] { return lyra::profile::Profile{}; };
        b.apply = [](const lyra::profile::Profile &) {};
        lyra::profile::ProfileManager pm(b, lyra::profile::ProfileStore(&settings));
        pm.saveAs(QStringLiteral("Contest"));
        pm.saveAs(QStringLiteral("Rag chew"));
        pm.load(QStringLiteral("Contest"));
        pm.loadByUser(QStringLiteral("Rag chew"));
        pm.remove(QStringLiteral("Contest"));
        settings.sync();
        check("saving, loading and removing profiles leaves every mcp/ key", liveMcp() == before);
    }

    std::printf(g_failures ? "backup_mcp: %d FAILED\n" : "backup_mcp: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}
