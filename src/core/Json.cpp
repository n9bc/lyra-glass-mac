// Lyra — lyra::core::Json: the value lives in plain C++; parse and dump go
// through QJsonDocument for now (ticket 04), so the text is byte-for-byte
// what the engine already writes.  See core/Json.h.
#include "core/Json.h"

#include <QByteArray>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QJsonValue>
#include <QString>

#include <cmath>
#include <limits>

namespace lyra::core {

namespace {

const Json kNull;
const Json::Array kNoArray;
const Json::Object kNoObject;

// Whole-number doubles go to Qt as integers so they dump without a
// fraction or an exponent (Qt keeps integers exact up to 2^53).
constexpr double kExactInt = 9007199254740992.0;   // 2^53

QJsonValue toQt(const Json &j)
{
    switch (j.type()) {
    case Json::Type::Null:
        return QJsonValue(QJsonValue::Null);
    case Json::Type::Bool:
        return QJsonValue(j.toBool());
    case Json::Type::Number: {
        const double n = j.toDouble();
        if (std::trunc(n) == n && std::fabs(n) <= kExactInt)
            return QJsonValue(static_cast<qint64>(n));
        return QJsonValue(n);
    }
    case Json::Type::String:
        return QJsonValue(QString::fromStdString(j.toString()));
    case Json::Type::Array: {
        QJsonArray a;
        for (const Json &e : j.toArray())
            a.append(toQt(e));
        return a;
    }
    case Json::Type::Object: {
        QJsonObject o;
        for (const auto &[k, v] : j.toObject())
            o.insert(QString::fromStdString(k), toQt(v));
        return o;
    }
    }
    return QJsonValue(QJsonValue::Null);
}

Json fromQt(const QJsonValue &q)
{
    switch (q.type()) {
    case QJsonValue::Bool:
        return Json(q.toBool());
    case QJsonValue::Double:
        return Json(q.toDouble());
    case QJsonValue::String:
        return Json(q.toString().toStdString());
    case QJsonValue::Array: {
        Json::Array a;
        const QJsonArray qa = q.toArray();
        a.reserve(static_cast<std::size_t>(qa.size()));
        for (const QJsonValue &e : qa)
            a.push_back(fromQt(e));
        return Json(std::move(a));
    }
    case QJsonValue::Object: {
        Json::Object o;
        const QJsonObject qo = q.toObject();
        for (auto it = qo.begin(); it != qo.end(); ++it)
            o.emplace(it.key().toStdString(), fromQt(it.value()));
        return Json(std::move(o));
    }
    case QJsonValue::Null:
    case QJsonValue::Undefined:
        break;
    }
    return Json();
}

} // namespace

bool Json::toBool(bool def) const
{
    return isBool() ? std::get<bool>(v_) : def;
}

double Json::toDouble(double def) const
{
    return isNumber() ? std::get<double>(v_) : def;
}

int Json::toInt(int def) const
{
    if (!isNumber())
        return def;
    const double n = std::get<double>(v_);
    if (std::trunc(n) != n
        || n < static_cast<double>(std::numeric_limits<int>::min())
        || n > static_cast<double>(std::numeric_limits<int>::max()))
        return def;
    return static_cast<int>(n);
}

long long Json::toInt64(long long def) const
{
    if (!isNumber())
        return def;
    const double n = std::get<double>(v_);
    // [-2^63, 2^63): both bounds are exact doubles.
    constexpr double kLo = -9223372036854775808.0;
    constexpr double kHi = 9223372036854775808.0;
    if (std::trunc(n) != n || n < kLo || n >= kHi)
        return def;
    return static_cast<long long>(n);
}

std::string Json::toString(std::string def) const
{
    return isString() ? std::get<std::string>(v_) : def;
}

const Json::Array &Json::toArray() const
{
    return isArray() ? std::get<Array>(v_) : kNoArray;
}

const Json::Object &Json::toObject() const
{
    return isObject() ? std::get<Object>(v_) : kNoObject;
}

const Json &Json::operator[](std::string_view key) const
{
    if (!isObject())
        return kNull;
    const Object &o = std::get<Object>(v_);
    const auto it = o.find(std::string(key));
    return it == o.end() ? kNull : it->second;
}

const Json &Json::operator[](std::size_t index) const
{
    if (!isArray())
        return kNull;
    const Array &a = std::get<Array>(v_);
    return index < a.size() ? a[index] : kNull;
}

bool Json::contains(std::string_view key) const
{
    return isObject() && std::get<Object>(v_).count(std::string(key)) != 0;
}

std::optional<Json> Json::parse(std::string_view utf8, ParseError *error)
{
    // QJsonDocument only takes an object or an array at the top, so wrap
    // the text in one array and take its single element back out.
    QByteArray wrapped;
    wrapped.reserve(static_cast<qsizetype>(utf8.size()) + 2);
    wrapped.append('[');
    wrapped.append(utf8.data(), static_cast<qsizetype>(utf8.size()));
    wrapped.append(']');

    QJsonParseError pe;
    const QJsonDocument doc = QJsonDocument::fromJson(wrapped, &pe);
    if (pe.error != QJsonParseError::NoError) {
        if (error) {
            error->message = pe.errorString().toStdString();
            // Offsets count the added '['; clamp into the caller's text.
            const qsizetype off = pe.offset > 0 ? pe.offset - 1 : 0;
            error->offset = std::min(static_cast<std::size_t>(off), utf8.size());
        }
        return std::nullopt;
    }
    const QJsonArray a = doc.array();
    if (a.size() != 1) {
        if (error) {
            error->message = a.isEmpty() ? "no JSON value" : "more than one JSON value";
            error->offset = 0;
        }
        return std::nullopt;
    }
    return fromQt(a.at(0));
}

std::string Json::dump(Format format) const
{
    if (isObject() || isArray()) {
        const QJsonValue q = toQt(*this);
        const QJsonDocument doc = isObject() ? QJsonDocument(q.toObject())
                                             : QJsonDocument(q.toArray());
        return doc.toJson(format == Format::Compact ? QJsonDocument::Compact
                                                    : QJsonDocument::Indented)
            .toStdString();
    }
    // A scalar: dump it inside a one-element array and strip the brackets.
    // A scalar has no layout, so both formats give the same text.
    QJsonArray a;
    a.append(toQt(*this));
    const QByteArray s = QJsonDocument(a).toJson(QJsonDocument::Compact);
    return s.mid(1, s.size() - 2).toStdString();
}

} // namespace lyra::core
