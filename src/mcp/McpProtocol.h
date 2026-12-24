// Lyra — MCP protocol: JSON-RPC 2.0 and the MCP methods a tools-only server
// answers, independent of the transport.
//
//   initialize                version negotiation, capabilities {tools},
//                             serverInfo "lyra", the instructions text
//   notifications/initialized, notifications/cancelled   accepted, no answer
//   ping                      {}
//   tools/list                every registered tool (no pagination)
//   tools/call                runs a tool: unknown tool -32602; bad arguments,
//                             a refusal or a failure come back as a result
//                             with isError true, so the model can read why
//
// A POST body holds one message or a batch (2025-03-26; later versions send
// none) of at most kMaxBatch.  The messages of a batch run in order until
// their answers reach kMaxBatchReplyBytes; the rest are not run, and each is
// answered with a -32600 error that says so.  Only notifications or responses
// in it: nothing to answer (the transport sends 202).  A body that is not
// JSON: HTTP 400 with a -32700 error.  A client's name and version are kept
// as printable text only.  Plain C++ and Qt Core.

#pragma once

#include "mcp/McpTool.h"

#include <QByteArray>
#include <QJsonObject>
#include <QString>
#include <QStringList>

#include <functional>
#include <optional>

namespace lyra::mcp {

struct ClientInfo {
    QString name;              // initialize's clientInfo.name ("claude-code")
    QString version;
    QString protocolVersion;   // the version agreed
    bool initialized = false;
};

class Protocol {
public:
    // The refusal this tool gets now ({"error": code, "message": ...}, as
    // ToolResult::error makes it); nullopt when it may run.  Asked before
    // every tools/call (after the arguments are checked).
    using Gate = std::function<std::optional<ToolResult>(const Tool &tool)>;
    // After every tools/call: what ran, with what, and how it came out.
    using CallLog = std::function<void(const QString &client, const QString &tool,
                                       const QJsonObject &args, const ToolResult &result,
                                       qint64 elapsedMs)>;
    using Text = std::function<QString()>;

    explicit Protocol(const ToolRegistry *registry);

    void setServerVersion(const QString &v) { serverVersion_ = v; }
    void setInstructions(Text t) { instructions_ = std::move(t); }
    void setGate(Gate g) { gate_ = std::move(g); }
    void setCallLog(CallLog l) { callLog_ = std::move(l); }

    struct Reply {
        int httpStatus = 200;
        QByteArray body;   // empty: answer 202 with no body
    };
    Reply handle(const QByteArray &body, ClientInfo *client);

    // Newest first.
    static QStringList supportedVersions();
    // An MCP-Protocol-Version header this server accepts (absent is fine).
    static bool acceptsProtocolHeader(const QByteArray &value);

    static constexpr int kMaxBatch = 16;
    static constexpr qsizetype kMaxBatchReplyBytes = 4 * 1024 * 1024;

    // JSON-RPC error codes.
    static constexpr int kParseError = -32700;
    static constexpr int kInvalidRequest = -32600;
    static constexpr int kMethodNotFound = -32601;
    static constexpr int kInvalidParams = -32602;
    static constexpr int kInternalError = -32603;

private:
    // The answer to one message; isNull when it needs none.
    QJsonObject handleOne(const QJsonValue &msg, ClientInfo *client);
    QJsonObject initialize(const QJsonObject &params, ClientInfo *client);
    QJsonObject callTool(const QJsonObject &params, ClientInfo *client, QJsonObject *error);

    const ToolRegistry *registry_ = nullptr;
    QString serverVersion_ = QStringLiteral("0");
    Text instructions_;
    Gate gate_;
    CallLog callLog_;
};

// A tool result as MCP's CallToolResult: the data as pretty JSON text.
QJsonObject toCallToolResult(const ToolResult &r);

}  // namespace lyra::mcp
