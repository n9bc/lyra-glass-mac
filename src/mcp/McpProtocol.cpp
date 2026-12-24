// Lyra — MCP protocol.  See McpProtocol.h.

#include "mcp/McpProtocol.h"

#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonParseError>

#include <exception>

namespace lyra::mcp {

namespace {

QJsonObject rpcError(const QJsonValue &id, int code, const QString &message)
{
    QJsonObject e;
    e.insert(QStringLiteral("code"), code);
    e.insert(QStringLiteral("message"), message);
    QJsonObject o;
    o.insert(QStringLiteral("jsonrpc"), QStringLiteral("2.0"));
    o.insert(QStringLiteral("id"), id.isUndefined() ? QJsonValue(QJsonValue::Null) : id);
    o.insert(QStringLiteral("error"), e);
    return o;
}

QJsonObject rpcResult(const QJsonValue &id, const QJsonObject &result)
{
    QJsonObject o;
    o.insert(QStringLiteral("jsonrpc"), QStringLiteral("2.0"));
    o.insert(QStringLiteral("id"), id);
    o.insert(QStringLiteral("result"), result);
    return o;
}

bool validId(const QJsonValue &id)
{
    return id.isString() || id.isDouble();
}

// A client's own label as a log line and the console's badge take it:
// printable characters only (no line breaks, escapes or direction marks),
// spaces collapsed, at most max UTF-16 units and never half a pair.
QString printableLabel(const QString &in, qsizetype max)
{
    QString out;
    for (const uint cp : in.toUcs4()) {
        const char32_t c = char32_t(cp);
        if (QChar::isSpace(c)) out += QLatin1Char(' ');
        else if (QChar::isPrint(c)) out += QString::fromUcs4(&c, 1);
    }
    out = out.simplified();
    if (out.size() > max) {
        out.truncate(max);
        if (out.back().isHighSurrogate()) out.chop(1);
    }
    return out;
}

}  // namespace

QJsonObject toCallToolResult(const ToolResult &r)
{
    QJsonObject text;
    text.insert(QStringLiteral("type"), QStringLiteral("text"));
    text.insert(QStringLiteral("text"),
                QString::fromUtf8(QJsonDocument(r.data).toJson(QJsonDocument::Indented)));
    QJsonObject out;
    out.insert(QStringLiteral("content"), QJsonArray{text});
    out.insert(QStringLiteral("isError"), r.isError);
    return out;
}

Protocol::Protocol(const ToolRegistry *registry) : registry_(registry) {}

QStringList Protocol::supportedVersions()
{
    return {QStringLiteral("2025-11-25"), QStringLiteral("2025-06-18"),
            QStringLiteral("2025-03-26"), QStringLiteral("2024-11-05")};
}

bool Protocol::acceptsProtocolHeader(const QByteArray &value)
{
    const QByteArray v = value.trimmed();
    return v.isEmpty() || supportedVersions().contains(QString::fromLatin1(v));
}

Protocol::Reply Protocol::handle(const QByteArray &body, ClientInfo *client)
{
    Reply out;
    QJsonParseError pe{};
    const QJsonDocument doc = QJsonDocument::fromJson(body, &pe);
    if (pe.error != QJsonParseError::NoError || doc.isNull()) {
        out.httpStatus = 400;
        out.body = QJsonDocument(rpcError(QJsonValue::Null, kParseError,
                                          QStringLiteral("Parse error: %1").arg(pe.errorString())))
                       .toJson(QJsonDocument::Compact);
        return out;
    }
    if (doc.isArray()) {
        const QJsonArray batch = doc.array();
        if (batch.isEmpty()) {
            out.httpStatus = 400;
            out.body = QJsonDocument(rpcError(QJsonValue::Null, kInvalidRequest,
                                              QStringLiteral("Invalid Request: empty batch")))
                           .toJson(QJsonDocument::Compact);
            return out;
        }
        if (batch.size() > kMaxBatch) {
            out.httpStatus = 400;
            out.body = QJsonDocument(rpcError(QJsonValue::Null, kInvalidRequest,
                                              QStringLiteral("Invalid Request: at most %1 messages in a batch")
                                                  .arg(kMaxBatch)))
                           .toJson(QJsonDocument::Compact);
            return out;
        }
        QJsonArray answers;
        qsizetype replyBytes = 0;
        for (const QJsonValue &m : batch) {
            if (replyBytes > kMaxBatchReplyBytes) {
                // Not run, so nothing it would do happens unanswered.
                const QJsonValue id = m.toObject().value(QStringLiteral("id"));
                if (m.isObject() && validId(id))
                    answers.append(rpcError(id, kInvalidRequest,
                                            QStringLiteral("Not run: the batch's answers reached %1 MB; send "
                                                           "it on its own")
                                                .arg(kMaxBatchReplyBytes / (1024 * 1024))));
                continue;
            }
            const QJsonObject a = handleOne(m, client);
            if (a.isEmpty()) continue;
            replyBytes += QJsonDocument(a).toJson(QJsonDocument::Compact).size();
            answers.append(a);
        }
        if (!answers.isEmpty()) out.body = QJsonDocument(answers).toJson(QJsonDocument::Compact);
        else out.httpStatus = 202;
        return out;
    }
    const QJsonObject a = handleOne(doc.object(), client);
    if (a.isEmpty()) {
        out.httpStatus = 202;
        return out;
    }
    out.body = QJsonDocument(a).toJson(QJsonDocument::Compact);
    return out;
}

QJsonObject Protocol::handleOne(const QJsonValue &msgValue, ClientInfo *client)
{
    if (!msgValue.isObject())
        return rpcError(QJsonValue::Null, kInvalidRequest, QStringLiteral("Invalid Request"));
    const QJsonObject msg = msgValue.toObject();
    if (msg.value(QStringLiteral("jsonrpc")).toString() != QLatin1String("2.0"))
        return rpcError(msg.value(QStringLiteral("id")), kInvalidRequest,
                        QStringLiteral("Invalid Request: jsonrpc must be \"2.0\""));

    const bool hasId = msg.contains(QStringLiteral("id"));
    const QJsonValue id = msg.value(QStringLiteral("id"));
    const QString method = msg.value(QStringLiteral("method")).toString();

    // A response to something we sent (we send nothing): accept and drop.
    if (method.isEmpty() && (msg.contains(QStringLiteral("result")) || msg.contains(QStringLiteral("error"))))
        return {};
    if (method.isEmpty())
        return rpcError(id, kInvalidRequest, QStringLiteral("Invalid Request: no method"));

    if (!hasId) {
        // A notification: nothing is answered, whatever it is.
        if (method == QLatin1String("notifications/initialized") && client) client->initialized = true;
        return {};
    }
    if (!validId(id))
        return rpcError(QJsonValue::Null, kInvalidRequest, QStringLiteral("Invalid Request: bad id"));

    const QJsonValue paramsValue = msg.value(QStringLiteral("params"));
    if (!paramsValue.isUndefined() && !paramsValue.isNull() && !paramsValue.isObject())
        return rpcError(id, kInvalidParams, QStringLiteral("Invalid params: must be an object"));
    const QJsonObject params = paramsValue.toObject();

    if (method == QLatin1String("initialize")) return rpcResult(id, initialize(params, client));
    if (method == QLatin1String("ping")) return rpcResult(id, QJsonObject());
    if (method == QLatin1String("tools/list")) {
        QJsonArray tools;
        if (registry_)
            for (const Tool &t : registry_->tools()) tools.append(t.listEntry());
        QJsonObject r;
        r.insert(QStringLiteral("tools"), tools);
        return rpcResult(id, r);
    }
    if (method == QLatin1String("tools/call")) {
        QJsonObject error;
        const QJsonObject r = callTool(params, client, &error);
        if (!error.isEmpty())
            return rpcError(id, error.value(QStringLiteral("code")).toInt(),
                            error.value(QStringLiteral("message")).toString());
        return rpcResult(id, r);
    }
    return rpcError(id, kMethodNotFound, QStringLiteral("Method not found: %1").arg(method));
}

QJsonObject Protocol::initialize(const QJsonObject &params, ClientInfo *client)
{
    const QString asked = params.value(QStringLiteral("protocolVersion")).toString();
    const QStringList ours = supportedVersions();
    const QString agreed = ours.contains(asked) ? asked : ours.first();
    if (client) {
        const QJsonObject ci = params.value(QStringLiteral("clientInfo")).toObject();
        client->name = printableLabel(ci.value(QStringLiteral("name")).toString(), 80);
        client->version = printableLabel(ci.value(QStringLiteral("version")).toString(), 40);
        client->protocolVersion = agreed;
        client->initialized = false;
    }

    QJsonObject tools;
    tools.insert(QStringLiteral("listChanged"), false);
    QJsonObject caps;
    caps.insert(QStringLiteral("tools"), tools);

    QJsonObject info;
    info.insert(QStringLiteral("name"), QStringLiteral("lyra"));
    info.insert(QStringLiteral("title"), QStringLiteral("Lyra Mac Edition"));
    info.insert(QStringLiteral("version"), serverVersion_);

    QJsonObject r;
    r.insert(QStringLiteral("protocolVersion"), agreed);
    r.insert(QStringLiteral("capabilities"), caps);
    r.insert(QStringLiteral("serverInfo"), info);
    if (instructions_) {
        const QString text = instructions_();
        if (!text.isEmpty()) r.insert(QStringLiteral("instructions"), text);
    }
    return r;
}

QJsonObject Protocol::callTool(const QJsonObject &params, ClientInfo *client, QJsonObject *error)
{
    const QString name = params.value(QStringLiteral("name")).toString();
    const Tool *tool = registry_ ? registry_->find(name) : nullptr;
    if (!tool) {
        error->insert(QStringLiteral("code"), kInvalidParams);
        error->insert(QStringLiteral("message"), QStringLiteral("Unknown tool: %1").arg(name));
        return {};
    }
    const QJsonValue rawArgs = params.value(QStringLiteral("arguments"));
    const QString who = client ? client->name : QString();

    QElapsedTimer t;
    t.start();
    ToolResult result;
    QJsonObject args;
    const QString bad = validateArguments(tool->inputSchema, rawArgs, &args);
    if (!bad.isEmpty()) {
        args = rawArgs.toObject();
        result = ToolResult::error(QStringLiteral("invalid_arguments"), bad);
    } else if (std::optional<ToolResult> refused = gate_ ? gate_(*tool) : std::nullopt; refused) {
        result = std::move(*refused);
    } else if (!tool->handler) {
        result = ToolResult::error(QStringLiteral("internal"), QStringLiteral("this tool has no handler"));
    } else {
        try {
            result = tool->handler(args);
        } catch (const std::exception &e) {
            result = ToolResult::error(QStringLiteral("internal"), QString::fromUtf8(e.what()));
        } catch (...) {
            result = ToolResult::error(QStringLiteral("internal"), QStringLiteral("the tool failed"));
        }
    }
    if (callLog_) callLog_(who, name, args, result, t.elapsed());
    return toCallToolResult(result);
}

}  // namespace lyra::mcp
