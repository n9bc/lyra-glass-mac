// Lyra — MCP tools: what one tool is, the registry the server lists and calls,
// and the small JSON Schema subset the tools' arguments are checked against.
//
// A tool is a name, a description, an input schema, a kind and a handler.
// The kind decides its MCP annotations and which operator switch gates it:
//   Read      reads only (readOnlyHint), always allowed while the server runs
//   Control   changes receive or TX settings, never keys; gated by
//             "Allow MCP clients to control the radio"
//   Transmit  keys the transmitter; McpTxGuard decides every key-down
//   Stop      stop_transmit: unkeys, never gated
//
// A handler answers a JSON object, shown to the client as pretty JSON text,
// with isError for a refusal or a failure.
// Plain C++ and Qt Core, no QObject.  Main thread only.

#pragma once

#include <QJsonArray>
#include <QJsonObject>
#include <QJsonValue>
#include <QList>
#include <QString>
#include <QStringList>

#include <functional>
#include <optional>

namespace lyra::mcp {

enum class ToolKind { Read, Control, Transmit, Stop };

struct ToolResult {
    QJsonObject data;
    bool isError = false;

    static ToolResult ok(QJsonObject d) { return {std::move(d), false}; }
    // {"error": code, "message": message, ...extra}.  code is a short
    // snake_case reason a client can branch on ("not_allowed", "out_of_band").
    static ToolResult error(const QString &code, const QString &message,
                            QJsonObject extra = {});
};

struct Tool {
    QString name;
    QString title;
    QString description;
    QJsonObject inputSchema;   // a JSON Schema object (see schema:: below)
    ToolKind kind = ToolKind::Read;
    bool idempotent = true;    // a Control tool that adds or toggles says false
    std::function<ToolResult(const QJsonObject &args)> handler;

    // The MCP annotations for this tool's kind.
    QJsonObject annotations() const;
    // The tools/list entry: name, title, description, inputSchema, annotations.
    QJsonObject listEntry() const;
};

class ToolRegistry {
public:
    // A second tool with the same name replaces the first.
    void add(Tool t);
    const Tool *find(const QString &name) const;
    const QList<Tool> &tools() const { return tools_; }
    int size() const { return int(tools_.size()); }

private:
    QList<Tool> tools_;
};

// Builders for the schema subset the tools use: an object of named
// properties, each a boolean, integer, number, string (optionally an enum)
// or array, with optional bounds, and additionalProperties false.
namespace schema {

struct Prop {
    QString name;
    QJsonObject schema;
};

QJsonObject object(const QList<Prop> &props, const QStringList &required = {});
QJsonObject boolean(const QString &description);
QJsonObject integer(const QString &description, std::optional<qint64> minimum = {},
                    std::optional<qint64> maximum = {});
QJsonObject number(const QString &description, std::optional<double> minimum = {},
                   std::optional<double> maximum = {});
QJsonObject string(const QString &description, const QStringList &enumValues = {},
                   int maxLength = 0);
QJsonObject array(const QString &description, const QJsonObject &items, int maxItems = 0);

// The receiver argument every per-receiver tool takes (1 or 2).
QJsonObject receiver();

}  // namespace schema

// Checks args against schema (the subset above).  Empty when valid, else one
// line naming the first problem ("hz: must be at most 6000000000").  An
// absent or null args is checked as {}.  A number or boolean sent as a string
// ("14074000", "true") is taken as one, the way some clients send them;
// *normalized (when given) receives the arguments with those converted.
QString validateArguments(const QJsonObject &schema, const QJsonValue &args,
                          QJsonObject *normalized = nullptr);

}  // namespace lyra::mcp
