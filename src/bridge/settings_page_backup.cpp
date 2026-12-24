// Lyra — native Settings entries for the Backup & Restore page (SettingsDialog::
// buildBackupRestoreTab): export, snapshots, selective restore, the FFT cache
// rebuild and the factory reset.  Same lyra::backup calls as the classic tab.
//
// Left out on the Mac: "Share a layout", which exports the Qt dock
// arrangement that the native console doesn't use.

#include "bridge/settings_pages_internal.h"

#include "CwMacroModel.h"
#include "backup.h"
#include "mcp/McpServer.h"
#include "wdsp_native.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QSettings>
#include <QVariantList>
#include <QVariantMap>

namespace lyra::bridge::settings_pages {

namespace {

int keepCount()
{
    return QSettings().value(QLatin1String(lyra::backup::kKeepCount),
                             lyra::backup::kKeepCountDefault).toInt();
}

QString withLyraSuffix(QString path)
{
    if (!path.endsWith(QStringLiteral(".lyra"), Qt::CaseInsensitive)) path += QStringLiteral(".lyra");
    return path;
}

void rememberExportDir(const QString &path)
{
    QSettings().setValue(QStringLiteral("backup/lastExportDir"), QFileInfo(path).absolutePath());
}

// Only files in the snapshot folder may be deleted from the page.
bool isSnapshot(const QString &path)
{
    const QFileInfo f(path);
    return f.isFile() && f.absoluteDir().canonicalPath()
                             == QDir(lyra::backup::snapshotDir()).canonicalPath();
}

// Reopens the app once this process has exited, so two copies never hold the
// radio at once.  The bundle path is passed as an argument, not spliced into
// the script.  Gives up after 30 s if the quit stalls.
bool relaunchAfterQuit()
{
    QDir bundle(QCoreApplication::applicationDirPath());   // .app/Contents/MacOS
    if (!bundle.cdUp() || !bundle.cdUp() || !bundle.path().endsWith(QStringLiteral(".app"))) return false;
    const QString script = QStringLiteral(
        "i=0; while kill -0 \"$1\" 2>/dev/null && [ $i -lt 60 ]; do sleep 0.5; i=$((i+1)); done; "
        "/usr/bin/open \"$2\"");
    const bool ok = QProcess::startDetached(
        QStringLiteral("/bin/sh"),
        {QStringLiteral("-c"), script, QStringLiteral("lyra-relaunch"),
         QString::number(QCoreApplication::applicationPid()), bundle.absolutePath()});
    if (ok) QCoreApplication::quit();
    return ok;
}

} // namespace

void registerBackupPage(Table &t)
{
    // Newest first: [{path, name, automatic, when (ISO 8601)}].
    t.entries["backup.snapshots"] = {[](const Services &) -> QVariant {
        QVariantList out;
        for (const lyra::backup::SnapInfo &si : lyra::backup::listSnapshots())
            out.append(QVariantMap{{QStringLiteral("path"), si.path},
                                   {QStringLiteral("name"), si.name},
                                   {QStringLiteral("automatic"), si.automatic},
                                   {QStringLiteral("when"), si.when.toString(Qt::ISODate)}});
        return out;
    }, nullptr};
    // Typed, so a value stored as text still reads as a number.
    auto intSetting = [&t](const char *name, const char *path, int def, int lo, int hi) {
        t.entries[name] = {
            [path, def](const Services &) -> QVariant { return QSettings().value(QLatin1String(path), def).toInt(); },
            [path, lo, hi](const Services &, const QVariant &v) -> bool {
                bool ok = false;
                const int n = v.toInt(&ok);
                if (!ok || n < lo || n > hi) return false;
                QSettings().setValue(QLatin1String(path), n);
                return true;
            }};
    };
    intSetting("backup.autoEvery", lyra::backup::kAutoEvery, lyra::backup::kAutoEveryDefault, 0, 100);
    intSetting("backup.keepCount", lyra::backup::kKeepCount, lyra::backup::kKeepCountDefault, 1, 50);
    t.entries["backup.dir"] = {[](const Services &) -> QVariant { return lyra::backup::snapshotDir(); }, nullptr};
    t.entries["backup.wisdomPath"] = {[](const Services &) -> QVariant {
        return lyra::dsp::WdspNative::wisdomFilePath();
    }, nullptr};

    t.actions["backup.export"] = [](const Services &, const QVariant &arg) -> QVariant {
        const QString path = withLyraSuffix(arg.toString());
        if (arg.toString().isEmpty() || !lyra::backup::exportToFile(path)) return false;
        rememberExportDir(path);
        return true;
    };
    // An optional name; true when the snapshot was written.
    t.actions["backup.snapshot"] = [](const Services &, const QVariant &arg) -> QVariant {
        return !lyra::backup::saveSnapshot(arg.toString().trimmed(), /*automatic=*/false, keepCount()).isEmpty();
    };
    // {from, to}: copies a snapshot out, e.g. before a reinstall.
    t.actions["backup.exportSnapshot"] = [](const Services &, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        const QString src = m.value(QStringLiteral("from")).toString();
        const QString dst = withLyraSuffix(m.value(QStringLiteral("to")).toString());
        if (!isSnapshot(src) || m.value(QStringLiteral("to")).toString().isEmpty()) return false;
        if (QFileInfo(src).absoluteFilePath() == QFileInfo(dst).absoluteFilePath()) return false;
        QFile::remove(dst);   // the save panel already confirmed the overwrite
        if (!QFile::copy(src, dst)) return false;
        rememberExportDir(dst);
        return true;
    };
    // The page confirms first.
    t.actions["backup.deleteSnapshot"] = [](const Services &, const QVariant &arg) -> QVariant {
        if (!isSnapshot(arg.toString())) return false;
        lyra::backup::deleteSnapshot(arg.toString());
        return true;
    };

    // The groups a file can restore: [{id, label, desc, layout}], in display
    // order, "Everything else" last.  Empty when it isn't a Lyra backup.
    t.actions["backup.sections"] = [](const Services &, const QVariant &arg) -> QVariant {
        const QSet<QString> present = lyra::backup::sectionsPresentInFile(arg.toString());
        QVariantList out;
        auto add = [&](const QString &id, const QString &label, const QString &desc, bool layout) {
            if (present.contains(id))
                out.append(QVariantMap{{QStringLiteral("id"), id}, {QStringLiteral("label"), label},
                                       {QStringLiteral("desc"), desc}, {QStringLiteral("layout"), layout}});
        };
        for (const lyra::backup::Section &s : lyra::backup::sections()) add(s.id, s.label, s.desc, s.layout);
        add(lyra::backup::advancedId(), QStringLiteral("Everything else (advanced)"),
            QStringLiteral("Update checks, help-window state and any other stray settings not covered above"), false);
        return out;
    };
    // {path, sections: [id]} -> the number of settings written.  The MCP
    // server section takes effect at once, and so do the CW macros, whose next
    // edit would write the old ones back; everything else on restart.
    t.actions["backup.restore"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        QSet<QString> ids;
        for (const QVariant &v : m.value(QStringLiteral("sections")).toList()) ids.insert(v.toString());
        if (ids.isEmpty()) return 0;
        const int n = lyra::backup::restoreFromFile(m.value(QStringLiteral("path")).toString(), ids);
        if (n > 0 && s.mcp && ids.contains(QStringLiteral("mcp"))) s.mcp->reloadRestorableSettings();
        if (n > 0 && s.cwMacros && ids.contains(QStringLiteral("cw"))) s.cwMacros->reloadRestored();
        return n;
    };

    t.actions["backup.rebuildWisdom"] = [](const Services &, const QVariant &) -> QVariant {
        return lyra::dsp::WdspNative::deleteWisdom();
    };
    // Snapshot first, then arm the next-launch clear that main.cpp performs.
    t.actions["backup.factoryReset"] = [](const Services &, const QVariant &) -> QVariant {
        lyra::backup::saveSnapshot(QStringLiteral("Before factory reset"), /*automatic=*/false, keepCount());
        QSettings s;
        s.setValue(QStringLiteral("app/factoryResetPending"), true);
        s.sync();
        return true;
    };
    t.actions["backup.restart"] = [](const Services &, const QVariant &) -> QVariant {
        QSettings().sync();
        return relaunchAfterQuit();
    };
}

} // namespace lyra::bridge::settings_pages
