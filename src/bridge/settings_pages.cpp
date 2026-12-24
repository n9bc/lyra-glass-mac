// Lyra — the native Settings pages' entry points.  See settings_pages.h.
// The per-page entries live in settings_page_*.cpp; each mirrors its
// SettingsDialog::build*Tab(): same objects, same setters, same side effects.

#include "bridge/settings_pages_internal.h"
#include "bridge/settings_qs_guard.h"

#include "hl2_stream.h"
#include "metermodel.h"
#include "recorder/RecorderEngine.h"
#include "recorder/SessionConverter.h"
#include "tx/VoiceKeyer.h"
#include "wdsp_engine.h"
#include "tunermemory.h"
#include "wxservice.h"

#include <QMetaProperty>
#include <QSet>
#include <QSettings>

namespace lyra::bridge::settings_pages {

namespace {

const QString kQs = QStringLiteral("qs:");

// "<object>:<property>" — a Q_PROPERTY of one of the dialog's objects.  The
// objects a page may address this way, by the name the key uses.
QObject *serviceObject(const Services &s, const QString &name)
{
    if (name == QLatin1String("meter")) return s.meter;
    if (name == QLatin1String("stream")) return s.stream;
    if (name == QLatin1String("engine")) return s.engine;
    if (name == QLatin1String("voicekeyer")) return s.voiceKeyer;
    if (name == QLatin1String("recorder")) return s.recorder;
    if (name == QLatin1String("converter")) return s.converter;
    if (name == QLatin1String("tuner")) return s.tuner;
    return nullptr;
}

bool splitPropertyKey(const QString &key, QString *object, QByteArray *property)
{
    const int colon = key.indexOf(QLatin1Char(':'));
    if (colon <= 0 || key.startsWith(QStringLiteral("qs:"))) return false;
    *object = key.left(colon);
    *property = key.mid(colon + 1).toUtf8();
    return !property->isEmpty();
}

QMetaProperty findProperty(QObject *o, const QByteArray &name)
{
    if (!o) return {};
    const int idx = o->metaObject()->indexOfProperty(name.constData());
    return idx < 0 ? QMetaProperty() : o->metaObject()->property(idx);
}

// QSettings keys whose write needs the owning service to re-read its config.
void afterQSettingsWrite(const Services &s, const QString &path)
{
    if (path.startsWith(QStringLiteral("wx/")) && s.wx) s.wx->reloadConfig();
}

// The family whose prefix starts key, and the rest of key after it.
const Family *familyFor(const Table &t, const QString &key, QString *name)
{
    const std::string k = key.toStdString();
    for (const auto &[prefix, family] : t.families) {
        if (k.size() > prefix.size() && k.compare(0, prefix.size(), prefix) == 0) {
            *name = key.mid(qsizetype(prefix.size()));
            return &family;
        }
    }
    return nullptr;
}

const Table &table()
{
    static const Table t = [] {
        Table t;
        registerUtilityPages(t);
        registerAudioPage(t);
        registerRecordingPage(t);
        registerProfilesPage(t);
        registerBackupPage(t);
        registerNetworkPage(t);
        registerMcpPage(t);
        registerTxPages(t);
        registerPaGainPage(t);
        registerFiltersPage(t);
        registerHardwarePage(t);
        registerGlassPages(t);
        return t;
    }();
    return t;
}

} // namespace

QVariant value(const Services &s, const QString &key, const QVariant &fallback)
{
    if (key.startsWith(kQs)) {
        const QString path = key.mid(kQs.size());
        // The MCP token is never read this way (settings_qs_guard.h).
        if (!qsReadable(path)) return {};
        return QSettings().value(path, fallback);
    }
    QString object;
    QByteArray property;
    if (splitPropertyKey(key, &object, &property)) {
        QObject *o = serviceObject(s, object);
        const QMetaProperty p = findProperty(o, property);
        return p.isValid() ? p.read(o) : fallback;
    }
    const auto it = table().entries.find(key.toStdString());
    QVariant v;
    if (it != table().entries.end()) {
        v = it->second.get(s);
    } else {
        QString name;
        const Family *f = familyFor(table(), key, &name);
        if (!f) return {};
        v = f->get(s, name);
    }
    return v.isValid() ? v : fallback;
}

// The "<object>:<property>" keys a page may WRITE.  Reads are open; writes are
// an allowlist because several writable properties transmit or arm transmit
// (HL2Stream voxEnabled / tuneEnabled / twoToneEnabled / paEnabled /
// txDriveLevel, VoiceKeyer live), and keying must only ever go through
// TxController.  Every meter property is a display setting.
static bool writableByKey(const QString &object, const QByteArray &property)
{
    if (object == QLatin1String("meter")) return true;
    static const QSet<QString> allowed = {
        QStringLiteral("voicekeyer:recordMaxSec"), QStringLiteral("voicekeyer:recordDelaySec"),
        QStringLiteral("recorder:snapshotsOn"),    QStringLiteral("recorder:snapshotsPerMin"),
        QStringLiteral("converter:ffmpegPath"),
        QStringLiteral("tuner:activeAntenna"),     QStringLiteral("tuner:matchToleranceHz"),
    };
    return allowed.contains(object + QLatin1Char(':') + QString::fromLatin1(property));
}

bool setValue(const Services &s, const QString &key, const QVariant &value)
{
    if (key.startsWith(kQs)) {
        const QString path = key.mid(kQs.size());
        // No mcp/ key is written this way (settings_qs_guard.h).
        if (path.isEmpty() || !value.isValid() || !qsWritable(path)) return false;
        QSettings().setValue(path, value);
        afterQSettingsWrite(s, path);
        return true;
    }
    QString object;
    QByteArray property;
    if (splitPropertyKey(key, &object, &property)) {
        if (!writableByKey(object, property)) return false;
        QObject *o = serviceObject(s, object);
        const QMetaProperty p = findProperty(o, property);
        if (!p.isValid() || !p.isWritable()) return false;
        QVariant v = value;
        if (!v.convert(p.metaType())) return false;
        return p.write(o, v);
    }
    const auto it = table().entries.find(key.toStdString());
    if (it == table().entries.end()) {
        QString name;
        const Family *f = familyFor(table(), key, &name);
        return f && f->set && f->set(s, name, value);
    }
    if (!it->second.set) return false;
    return it->second.set(s, value);
}

QVariant action(const Services &s, const QString &name, const QVariant &arg)
{
    const auto it = table().actions.find(name.toStdString());
    return it == table().actions.end() ? QVariant() : it->second(s, arg);
}

} // namespace lyra::bridge::settings_pages
