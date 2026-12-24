// Lyra — MCP tools.  See McpTool.h.

#include "mcp/McpTool.h"

#include <cmath>

namespace lyra::mcp {

ToolResult ToolResult::error(const QString &code, const QString &message, QJsonObject extra)
{
    extra.insert(QStringLiteral("error"), code);
    extra.insert(QStringLiteral("message"), message);
    return {std::move(extra), true};
}

QJsonObject Tool::annotations() const
{
    QJsonObject a;
    switch (kind) {
    case ToolKind::Read:
        a.insert(QStringLiteral("readOnlyHint"), true);
        a.insert(QStringLiteral("openWorldHint"), false);
        break;
    case ToolKind::Control:
        a.insert(QStringLiteral("readOnlyHint"), false);
        a.insert(QStringLiteral("destructiveHint"), false);
        a.insert(QStringLiteral("idempotentHint"), idempotent);
        a.insert(QStringLiteral("openWorldHint"), false);
        break;
    case ToolKind::Transmit:
        // Keying puts RF on the air: outside the program, and not undone by
        // calling again.
        a.insert(QStringLiteral("readOnlyHint"), false);
        a.insert(QStringLiteral("destructiveHint"), true);
        a.insert(QStringLiteral("idempotentHint"), false);
        a.insert(QStringLiteral("openWorldHint"), true);
        break;
    case ToolKind::Stop:
        a.insert(QStringLiteral("readOnlyHint"), false);
        a.insert(QStringLiteral("destructiveHint"), false);
        a.insert(QStringLiteral("idempotentHint"), true);
        a.insert(QStringLiteral("openWorldHint"), false);
        break;
    }
    if (!title.isEmpty()) a.insert(QStringLiteral("title"), title);
    return a;
}

QJsonObject Tool::listEntry() const
{
    QJsonObject e;
    e.insert(QStringLiteral("name"), name);
    if (!title.isEmpty()) e.insert(QStringLiteral("title"), title);
    e.insert(QStringLiteral("description"), description);
    QJsonObject in = inputSchema;
    if (in.isEmpty()) in.insert(QStringLiteral("type"), QStringLiteral("object"));
    if (!in.contains(QStringLiteral("properties")))
        in.insert(QStringLiteral("properties"), QJsonObject());
    e.insert(QStringLiteral("inputSchema"), in);
    e.insert(QStringLiteral("annotations"), annotations());
    return e;
}

void ToolRegistry::add(Tool t)
{
    for (Tool &have : tools_) {
        if (have.name == t.name) {
            have = std::move(t);
            return;
        }
    }
    tools_.append(std::move(t));
}

const Tool *ToolRegistry::find(const QString &name) const
{
    for (const Tool &t : tools_)
        if (t.name == name) return &t;
    return nullptr;
}

namespace schema {

QJsonObject object(const QList<Prop> &props, const QStringList &required)
{
    QJsonObject p;
    for (const Prop &x : props) p.insert(x.name, x.schema);
    QJsonObject o;
    o.insert(QStringLiteral("type"), QStringLiteral("object"));
    o.insert(QStringLiteral("properties"), p);
    if (!required.isEmpty()) o.insert(QStringLiteral("required"), QJsonArray::fromStringList(required));
    o.insert(QStringLiteral("additionalProperties"), false);
    return o;
}

static QJsonObject typed(const char *type, const QString &description)
{
    QJsonObject o;
    o.insert(QStringLiteral("type"), QLatin1String(type));
    if (!description.isEmpty()) o.insert(QStringLiteral("description"), description);
    return o;
}

QJsonObject boolean(const QString &description) { return typed("boolean", description); }

QJsonObject integer(const QString &description, std::optional<qint64> minimum,
                    std::optional<qint64> maximum)
{
    QJsonObject o = typed("integer", description);
    if (minimum) o.insert(QStringLiteral("minimum"), double(*minimum));
    if (maximum) o.insert(QStringLiteral("maximum"), double(*maximum));
    return o;
}

QJsonObject number(const QString &description, std::optional<double> minimum,
                   std::optional<double> maximum)
{
    QJsonObject o = typed("number", description);
    if (minimum) o.insert(QStringLiteral("minimum"), *minimum);
    if (maximum) o.insert(QStringLiteral("maximum"), *maximum);
    return o;
}

QJsonObject string(const QString &description, const QStringList &enumValues, int maxLength)
{
    QJsonObject o = typed("string", description);
    if (!enumValues.isEmpty()) o.insert(QStringLiteral("enum"), QJsonArray::fromStringList(enumValues));
    if (maxLength > 0) o.insert(QStringLiteral("maxLength"), maxLength);
    return o;
}

QJsonObject array(const QString &description, const QJsonObject &items, int maxItems)
{
    QJsonObject o = typed("array", description);
    o.insert(QStringLiteral("items"), items);
    if (maxItems > 0) o.insert(QStringLiteral("maxItems"), maxItems);
    return o;
}

QJsonObject receiver()
{
    return integer(QStringLiteral("Which receiver: 1 (RX1) or 2 (RX2); the selected one if left out"),
                   1, 2);
}

}  // namespace schema

namespace {

QString fmtNumber(double v)
{
    if (std::floor(v) == v && std::fabs(v) < 9.0e15) return QString::number(qint64(v));
    return QString::number(v, 'g', 12);
}

// A number or boolean sent as a string, converted; the value itself otherwise.
QJsonValue coerce(const QString &type, const QJsonValue &v)
{
    if (!v.isString()) return v;
    const QString s = v.toString().trimmed();
    if (type == QLatin1String("boolean")) {
        if (s.compare(QLatin1String("true"), Qt::CaseInsensitive) == 0) return true;
        if (s.compare(QLatin1String("false"), Qt::CaseInsensitive) == 0) return false;
        return v;
    }
    if (type == QLatin1String("number") || type == QLatin1String("integer")) {
        bool ok = false;
        const double d = s.toDouble(&ok);
        if (ok && std::isfinite(d)) return d;
    }
    return v;
}

QString checkValue(const QString &path, const QJsonObject &sch, QJsonValue &v);

QString checkObject(const QString &path, const QJsonObject &sch, QJsonObject &obj)
{
    const QJsonObject props = sch.value(QStringLiteral("properties")).toObject();
    const bool closed = sch.value(QStringLiteral("additionalProperties")) == QJsonValue(false);
    const QString prefix = path.isEmpty() ? QString() : path + QLatin1Char('.');
    for (auto it = obj.begin(); it != obj.end(); ++it) {
        if (!props.contains(it.key())) {
            if (closed) {
                QStringList known = props.keys();
                return QStringLiteral("%1%2: not an argument of this tool (it takes: %3)")
                    .arg(prefix, it.key(),
                         known.isEmpty() ? QStringLiteral("none") : known.join(QStringLiteral(", ")));
            }
            continue;
        }
        QJsonValue val = it.value();
        const QString err = checkValue(prefix + it.key(), props.value(it.key()).toObject(), val);
        if (!err.isEmpty()) return err;
        it.value() = val;
    }
    const QJsonArray req = sch.value(QStringLiteral("required")).toArray();
    for (const QJsonValue &r : req) {
        if (!obj.contains(r.toString()))
            return QStringLiteral("%1%2: required").arg(prefix, r.toString());
    }
    return {};
}

QString checkValue(const QString &path, const QJsonObject &sch, QJsonValue &v)
{
    const QString type = sch.value(QStringLiteral("type")).toString();
    if (type.isEmpty()) return {};
    v = coerce(type, v);
    if (type == QLatin1String("boolean")) {
        if (!v.isBool()) return QStringLiteral("%1: must be true or false").arg(path);
        return {};
    }
    if (type == QLatin1String("integer") || type == QLatin1String("number")) {
        if (!v.isDouble()) return QStringLiteral("%1: must be a number").arg(path);
        const double d = v.toDouble();
        if (!std::isfinite(d)) return QStringLiteral("%1: must be a finite number").arg(path);
        if (type == QLatin1String("integer") && std::floor(d) != d)
            return QStringLiteral("%1: must be a whole number").arg(path);
        if (sch.contains(QStringLiteral("minimum")) && d < sch.value(QStringLiteral("minimum")).toDouble())
            return QStringLiteral("%1: must be at least %2")
                .arg(path, fmtNumber(sch.value(QStringLiteral("minimum")).toDouble()));
        if (sch.contains(QStringLiteral("maximum")) && d > sch.value(QStringLiteral("maximum")).toDouble())
            return QStringLiteral("%1: must be at most %2")
                .arg(path, fmtNumber(sch.value(QStringLiteral("maximum")).toDouble()));
        return {};
    }
    if (type == QLatin1String("string")) {
        if (!v.isString()) return QStringLiteral("%1: must be a string").arg(path);
        const QString s = v.toString();
        const QJsonArray en = sch.value(QStringLiteral("enum")).toArray();
        if (!en.isEmpty()) {
            bool found = false;
            QStringList names;
            for (const QJsonValue &e : en) {
                names << e.toString();
                if (e.toString() == s) found = true;
            }
            if (!found) {
                // Accept a case-insensitive match and store the schema's spelling.
                for (const QString &n : names) {
                    if (n.compare(s, Qt::CaseInsensitive) == 0) {
                        v = n;
                        return {};
                    }
                }
                return QStringLiteral("%1: must be one of %2").arg(path, names.join(QStringLiteral(", ")));
            }
        }
        const int maxLen = sch.value(QStringLiteral("maxLength")).toInt(0);
        if (maxLen > 0 && s.size() > maxLen)
            return QStringLiteral("%1: at most %2 characters").arg(path).arg(maxLen);
        return {};
    }
    if (type == QLatin1String("array")) {
        if (!v.isArray()) return QStringLiteral("%1: must be an array").arg(path);
        QJsonArray a = v.toArray();
        const int maxItems = sch.value(QStringLiteral("maxItems")).toInt(0);
        if (maxItems > 0 && a.size() > maxItems)
            return QStringLiteral("%1: at most %2 items").arg(path).arg(maxItems);
        const QJsonObject items = sch.value(QStringLiteral("items")).toObject();
        for (int i = 0; i < a.size(); ++i) {
            QJsonValue e = a.at(i);
            const QString err = checkValue(QStringLiteral("%1[%2]").arg(path).arg(i), items, e);
            if (!err.isEmpty()) return err;
            a.replace(i, e);
        }
        v = a;
        return {};
    }
    if (type == QLatin1String("object")) {
        if (!v.isObject()) return QStringLiteral("%1: must be an object").arg(path);
        QJsonObject o = v.toObject();
        const QString err = checkObject(path, sch, o);
        if (!err.isEmpty()) return err;
        v = o;
        return {};
    }
    return {};
}

}  // namespace

QString validateArguments(const QJsonObject &schema, const QJsonValue &args, QJsonObject *normalized)
{
    QJsonObject obj;
    if (args.isObject()) obj = args.toObject();
    else if (!args.isUndefined() && !args.isNull())
        return QStringLiteral("arguments: must be an object");
    const QString err = checkObject(QString(), schema, obj);
    if (err.isEmpty() && normalized) *normalized = obj;
    return err;
}

}  // namespace lyra::mcp
