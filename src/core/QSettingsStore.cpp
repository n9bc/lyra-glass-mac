// Lyra — lyra::core::QSettingsStore on QSettings (ticket 04).
// See core/QSettingsStore.h.  Maps QVariant values onto the store's plist
// types; the conversions themselves are SettingsStore's, shared by every
// adapter.
#include "core/QSettingsStore.h"

#include <QByteArray>
#include <QFile>
#include <QSettings>
#include <QString>
#include <QStringList>
#include <QVariant>

#include <algorithm>
#include <limits>

namespace lyra::core {

struct QSettingsStore::Impl {
    std::unique_ptr<QSettings> s;
};

namespace {

QString qkey(std::string_view k)
{
    return QString::fromUtf8(k.data(), static_cast<qsizetype>(k.size()));
}

std::vector<std::string> sortedStd(const QStringList &l)
{
    std::vector<std::string> out;
    out.reserve(static_cast<std::size_t>(l.size()));
    for (const QString &s : l)
        out.push_back(s.toStdString());
    std::sort(out.begin(), out.end());
    return out;
}

} // namespace

QSettingsStore::QSettingsStore() : d_(std::make_unique<Impl>())
{
    d_->s = std::make_unique<QSettings>();
}

QSettingsStore::QSettingsStore(const std::string &organization, const std::string &application)
    : d_(std::make_unique<Impl>())
{
    d_->s = std::make_unique<QSettings>(QString::fromStdString(organization),
                                        QString::fromStdString(application));
}

QSettingsStore::QSettingsStore(std::unique_ptr<Impl> d) : d_(std::move(d)) {}

std::unique_ptr<QSettingsStore> QSettingsStore::fromPlistFile(const std::string &path)
{
    auto d = std::make_unique<Impl>();
    d->s = std::make_unique<QSettings>(QString::fromStdString(path), QSettings::NativeFormat);
    return std::unique_ptr<QSettingsStore>(new QSettingsStore(std::move(d)));
}

QSettingsStore::~QSettingsStore() = default;

std::optional<SettingValue> QSettingsStore::read(std::string_view key) const
{
    const QVariant v = d_->s->value(qkey(key));
    if (!v.isValid())
        return std::nullopt;
    switch (v.typeId()) {
    case QMetaType::Bool:
        return SettingValue(v.toBool());
    case QMetaType::Int:
    case QMetaType::UInt:
    case QMetaType::Long:
    case QMetaType::LongLong:
    case QMetaType::Short:
    case QMetaType::UShort:
    case QMetaType::ULong:
        return SettingValue(static_cast<long long>(v.toLongLong()));
    case QMetaType::ULongLong: {
        const qulonglong u = v.toULongLong();
        if (u > static_cast<qulonglong>(std::numeric_limits<long long>::max()))
            return SettingValue(static_cast<double>(u));
        return SettingValue(static_cast<long long>(u));
    }
    case QMetaType::Double:
    case QMetaType::Float:
        return SettingValue(v.toDouble());
    case QMetaType::QString:
        return SettingValue(v.toString().toStdString());
    case QMetaType::QByteArray: {
        const QByteArray b = v.toByteArray();
        return SettingValue(Bytes(b.begin(), b.end()));
    }
    case QMetaType::QStringList: {
        StringList l;
        for (const QString &s : v.toStringList())
            l.push_back(s.toStdString());
        return SettingValue(std::move(l));
    }
    case QMetaType::QVariantList: {
        StringList l;
        for (const QVariant &e : v.toList()) {
            if (e.typeId() != QMetaType::QString)
                return std::nullopt;   // a list of non-strings: not modelled
            l.push_back(e.toString().toStdString());
        }
        return SettingValue(std::move(l));
    }
    default:
        return std::nullopt;   // dictionaries, @Point / @Size ...
    }
}

void QSettingsStore::write(std::string_view key, const SettingValue &value)
{
    QVariant v;
    if (auto b = std::get_if<bool>(&value)) {
        v = *b;
    } else if (auto i = std::get_if<long long>(&value)) {
        // Small numbers as int, as the code wrote them before (both are a
        // plist <integer>).
        if (*i >= std::numeric_limits<int>::min() && *i <= std::numeric_limits<int>::max())
            v = static_cast<int>(*i);
        else
            v = static_cast<qlonglong>(*i);
    } else if (auto d = std::get_if<double>(&value)) {
        v = *d;
    } else if (auto s = std::get_if<std::string>(&value)) {
        v = QString::fromStdString(*s);
    } else if (auto l = std::get_if<StringList>(&value)) {
        QStringList ql;
        for (const std::string &s : *l)
            ql << QString::fromStdString(s);
        v = ql;
    } else if (auto y = std::get_if<Bytes>(&value)) {
        v = QByteArray(reinterpret_cast<const char *>(y->data()), static_cast<qsizetype>(y->size()));
    }
    d_->s->setValue(qkey(key), v);
}

void QSettingsStore::remove(std::string_view key) { d_->s->remove(qkey(key)); }

bool QSettingsStore::contains(std::string_view key) const { return d_->s->contains(qkey(key)); }

std::vector<std::string> QSettingsStore::childKeys(std::string_view group) const
{
    d_->s->beginGroup(qkey(group));
    const QStringList l = d_->s->childKeys();
    d_->s->endGroup();
    return sortedStd(l);
}

std::vector<std::string> QSettingsStore::childGroups(std::string_view group) const
{
    d_->s->beginGroup(qkey(group));
    const QStringList l = d_->s->childGroups();
    d_->s->endGroup();
    return sortedStd(l);
}

std::vector<std::string> QSettingsStore::allKeys() const { return sortedStd(d_->s->allKeys()); }

void QSettingsStore::sync() { d_->s->sync(); }

std::string QSettingsStore::fileName() const { return d_->s->fileName().toStdString(); }

void QSettingsStore::clearAll()
{
    d_->s->clear();
    d_->s->sync();
}

void QSettingsStore::removeBackingFile()
{
    d_->s->sync();
    QFile::remove(d_->s->fileName());
}

} // namespace lyra::core
