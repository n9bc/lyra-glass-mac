// Lyra — native Settings entries for the Recording page (SettingsDialog::
// buildRecordingTab): where sessions land, their limits, the saved sessions,
// and Convert to MP4.  Snapshots-on and the converter's busy / progress /
// ffmpeg path are Q_PROPERTYs ("recorder:snapshotsOn", "converter:busy"), so
// they need no entry here.

#include "bridge/settings_pages_internal.h"

#include "recorder/RecorderEngine.h"
#include "recorder/SessionConverter.h"

#include <QDir>
#include <QDirIterator>
#include <QFileInfo>
#include <QPointer>
#include <QVariantList>
#include <QVariantMap>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::recorder::RecorderConfig;

// One RecorderConfig field, written back through setConfig() as the classic
// tab's commit() does.
template <typename T>
void configEntry(Table &t, const char *name, T RecorderConfig::*field, T lo, T hi)
{
    t.entries[std::string("rec.") + name] = {
        [field](const Services &s) -> QVariant {
            return s.recorder ? QVariant::fromValue(s.recorder->config().*field) : QVariant();
        },
        [field, lo, hi](const Services &s, const QVariant &v) -> bool {
            if (!s.recorder || !v.canConvert<T>()) return false;
            const T x = v.value<T>();
            if (x < lo || x > hi) return false;
            RecorderConfig c = s.recorder->config();
            c.*field = x;
            s.recorder->setConfig(c);
            return true;
        }};
}

// A session folder the page names, accepted only when it sits directly
// inside the recordings folder: rename and delete must never reach anywhere
// else on disk, whatever the page sends.
QString sessionDir(const Services &s, const QVariant &path)
{
    if (!s.recorder) return {};
    const QFileInfo fi(path.toString());
    if (!fi.isDir()) return {};
    const QString root = QFileInfo(s.recorder->recordRoot()).canonicalFilePath();
    const QString dir = fi.canonicalFilePath();
    if (root.isEmpty() || dir.isEmpty() || QFileInfo(dir).dir().canonicalPath() != root)
        return {};
    return dir;
}

qint64 folderBytes(const QString &dir)
{
    qint64 sz = 0;
    QDirIterator it(dir, QDir::Files, QDirIterator::Subdirectories);
    while (it.hasNext()) { it.next(); sz += it.fileInfo().size(); }
    return sz;
}

// The last conversion's outcome, for the page's status line.
struct ConvState {
    QString message;
    bool failed = false;
    QPointer<lyra::recorder::SessionConverter> watched;
};

ConvState &convState()
{
    static ConvState st;
    return st;
}

void watchConverter(const Services &s)
{
    ConvState &st = convState();
    if (!s.converter || st.watched == s.converter) return;
    st.watched = s.converter;
    using lyra::recorder::SessionConverter;
    QObject::connect(s.converter, &SessionConverter::finished, s.converter,
                     [](const QString &, const QString &out) {
                         convState().message = QStringLiteral("Saved %1").arg(out);
                         convState().failed = false;
                     });
    QObject::connect(s.converter, &SessionConverter::error, s.converter,
                     [](const QString &m) {
                         convState().message = m;
                         convState().failed = true;
                     });
}

} // namespace

void registerRecordingPage(Table &t)
{
    t.entries["rec.root"] = {[](const Services &s) -> QVariant {
        return s.recorder ? QVariant(s.recorder->recordRoot()) : QVariant();
    }, nullptr};
    // "" restores the default folder.
    t.entries["rec.path"] = {
        [](const Services &s) -> QVariant {
            return s.recorder ? QVariant(s.recorder->config().path) : QVariant();
        },
        [](const Services &s, const QVariant &v) -> bool {
            if (!s.recorder) return false;
            const QString p = v.toString();
            if (!p.isEmpty() && !QFileInfo(p).isDir()) return false;
            RecorderConfig c = s.recorder->config();
            c.path = p;
            s.recorder->setConfig(c);
            return true;
        }};
    configEntry<double>(t, "snapshotsPerMin", &RecorderConfig::snapshotsPerMin, 1, 30);
    configEntry<int>(t, "splitMinutes", &RecorderConfig::splitMinutes, 0, 600);
    configEntry<int>(t, "splitMB", &RecorderConfig::splitMB, 0, 1000000);
    configEntry<int>(t, "hardLimitMin", &RecorderConfig::hardLimitMin, 0, 600);
    configEntry<qint64>(t, "capMB", &RecorderConfig::capMB, 0, 1000000);
    configEntry<bool>(t, "autoPrune", &RecorderConfig::autoPrune, false, true);

    // [{name, path, bytes}], newest first (folder names are timestamps).
    t.actions["rec.sessions"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.recorder) return QVariantList();
        QVariantList out;
        const auto subs = QDir(s.recorder->recordRoot()).entryInfoList(
            QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name | QDir::Reversed);
        for (const QFileInfo &sub : subs)
            out.append(QVariantMap{{QStringLiteral("name"), sub.fileName()},
                                   {QStringLiteral("path"), sub.absoluteFilePath()},
                                   {QStringLiteral("bytes"), folderBytes(sub.absoluteFilePath())}});
        return out;
    };
    // {path, new} -> "" on success, else the reason (the classic warnings).
    t.actions["rec.rename"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        const QString dir = sessionDir(s, m.value(QStringLiteral("path")));
        const QString newName = m.value(QStringLiteral("new")).toString().trimmed();
        if (dir.isEmpty()) return QStringLiteral("That session is no longer there.");
        if (newName.isEmpty() || newName == QDir(dir).dirName()) return QString();
        if (newName.contains(QLatin1Char('/')) || newName.contains(QLatin1Char('\\'))
            || newName == QLatin1String(".") || newName == QLatin1String(".."))
            return QStringLiteral("Use a simple folder name (no slashes).");
        QDir parent(dir);
        parent.cdUp();
        const QString newPath = parent.filePath(newName);
        if (QFileInfo::exists(newPath))
            return QStringLiteral("A session named “%1” already exists.").arg(newName);
        if (!QDir().rename(dir, newPath))
            return QStringLiteral("Couldn't rename the folder. Is it open in another window?");
        return QString();
    };
    // A list of session paths; permanently removes each folder.  The page
    // confirms first, as the classic tab does.
    t.actions["rec.delete"] = [](const Services &s, const QVariant &arg) -> QVariant {
        int removed = 0;
        for (const QVariant &p : arg.toList()) {
            const QString dir = sessionDir(s, p);
            if (!dir.isEmpty() && QDir(dir).removeRecursively()) ++removed;
        }
        return removed;
    };
    t.actions["rec.convert"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QString dir = sessionDir(s, arg);
        if (!s.converter || dir.isEmpty()) return false;
        watchConverter(s);
        convState().message.clear();
        return s.converter->convert(dir);
    };
    t.entries["rec.convertStatus"] = {[](const Services &s) -> QVariant {
        watchConverter(s);
        return QVariantMap{{QStringLiteral("message"), convState().message},
                           {QStringLiteral("failed"), convState().failed}};
    }, nullptr};
}

} // namespace lyra::bridge::settings_pages
