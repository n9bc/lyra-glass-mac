// Lyra — native Settings entries for the MCP page: the MCP server
// (src/mcp/McpServer.h), its transmit guard's state, and one switch per tool.
// Moved out of the Network page when MCP got its own page.

#include "bridge/settings_pages_internal.h"

#include "mcp/McpServer.h"
#include "mcp/McpTool.h"
#include "mcp/McpTxGuard.h"

#include <QRegularExpression>
#include <QVariantList>
#include <QVariantMap>

#include <cmath>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::mcp::McpServer;
using lyra::mcp::Tool;
using lyra::mcp::ToolKind;
using lyra::mcp::TxGuard;

// An access token as RFC 6750 spells a bearer token (letters, digits and
// - . _ ~ + /, then any '='), or empty for none.  That also keeps the client
// command safe to paste into a shell, and the header far inside the server's
// 16 KB limit.
bool mcpTokenOk(const QString &token)
{
    static const QRegularExpression re(QStringLiteral("^(?:[A-Za-z0-9._~+/-]+=*)?$"));
    const QString t = token.trimmed();
    return t.size() <= 512 && re.match(t).hasMatch();
}

// The line that adds Lyra to Claude Code: the endpoint, and the token as a
// bearer header when one is set.
QString mcpClientCommand(const McpServer &m)
{
    QString c = QStringLiteral("claude mcp add --transport http lyra ") + m.endpoint();
    if (!m.token().isEmpty())
        c += QStringLiteral(" --header \"Authorization: Bearer ") + m.token() + QLatin1Char('"');
    return c;
}

// MCP transmit as the card shows it.  Keying and OnAir show Stop, Stopped
// shows Re-arm.
enum class McpTx { Unavailable, Off, ServerOff, Allowed, Keying, OnAir, Stopped };

McpTx mcpTx(const McpServer &m)
{
    const TxGuard *g = m.txGuard();
    if (!g) return McpTx::Unavailable;
    // A key-down first, whatever the switches say, so the line never hides one.
    if (g->onAir()) return McpTx::OnAir;
    if (g->keyed()) return McpTx::Keying;
    if (!m.allowTransmit()) return McpTx::Off;
    // Starting the server, or allowing transmit again, re-arms the guard, so
    // an old stop only shows while it still blocks.
    if (!m.enabled()) return McpTx::ServerOff;
    if (g->blocked()) return McpTx::Stopped;
    return McpTx::Allowed;
}

// The card's TX line: off, allowed (with the limits), keying or on air (with
// the seconds left), or stopped until the operator re-arms (with why).
QString mcpTxLine(const McpServer &m)
{
    const TxGuard *g = m.txGuard();
    const McpTx st = mcpTx(m);
    if (st == McpTx::Unavailable) return QStringLiteral("MCP transmit is unavailable.");
    if (st == McpTx::Off) return QStringLiteral("Off: MCP clients cannot transmit.");
    if (st == McpTx::ServerOff) return QStringLiteral("Allowed, once the MCP server runs.");
    if (st == McpTx::Stopped) {
        const QString why = g->blockReason().isEmpty() ? QString() : QStringLiteral(": ") + g->blockReason();
        return QStringLiteral("Stopped%1. MCP clients cannot transmit until you re-arm.").arg(why);
    }
    if (st == McpTx::Allowed) {
        const lyra::mcp::TxLimits l = g->limits();
        return QStringLiteral("Allowed while the console's TX switch is on: up to %1 s a key-down, "
                              "at no more than %2% drive.")
            .arg(QString::number(l.maxSeconds), QString::number(qRound(l.maxDrivePct)));
    }
    // One arg() call for all three, so a client's name is never read as a %n.
    const QString kind = lyra::mcp::txKindLabel(g->kind());
    const QString who = g->client().isEmpty() ? QStringLiteral("an MCP client") : g->client();
    if (st == McpTx::Keying)
        return QStringLiteral("Keying %1 for %2: waiting for the radio.").arg(kind, who);
    return QStringLiteral("On air: %1 for %2, %3 s left.")
        .arg(kind, who, QString::number(int(std::ceil(g->secondsLeft()))));
}

void registerSwitches(Table &t)
{
    // The box is the operator's switch, not whether it listens: a port in use
    // leaves it on, and mcp.status says why.  Turning it on starts listening.
    bind(t, "mcp.enabled", &Services::mcp, &McpServer::enabled, &McpServer::setEnabled);
    // As an int: McpServer keeps a quint16, and the facade boxes only int, uint
    // and long long (facade_values.h).
    t.entries["mcp.port"] = {
        [](const Services &s) -> QVariant { return s.mcp ? QVariant(int(s.mcp->port())) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const int p = v.toInt(&ok);
            if (!s.mcp || !ok || p < 1024 || p > 65535) return false;
            // setPort restarts the server when it is on, so a taken old port
            // is retried on the new one at once.
            s.mcp->setPort(p);
            return true;
        }};
    bind(t, "mcp.allowControl", &Services::mcp, &McpServer::allowControl, &McpServer::setAllowControl);
    // The card asks before it turns this on.
    bind(t, "mcp.allowTransmit", &Services::mcp, &McpServer::allowTransmit, &McpServer::setAllowTransmit);
    bind(t, "mcp.txMaxSeconds", &Services::mcp, &McpServer::txMaxSeconds, &McpServer::setTxMaxSeconds,
         between(1, TxGuard::kMaxSecondsCeiling));
    bind(t, "mcp.txMaxDrivePct", &Services::mcp, &McpServer::txMaxDrivePct, &McpServer::setTxMaxDrivePct,
         between(0, 100));
    bind(t, "mcp.token", &Services::mcp, &McpServer::token, &McpServer::setToken, mcpTokenOk);

    t.entries["mcp.status"] = {[](const Services &s) -> QVariant {
        return s.mcp ? QVariant(s.mcp->statusText()) : QVariant();
    }, nullptr};
    // With mcp.enabled: on but not listening is an error the card shows in red.
    t.entries["mcp.listening"] = {[](const Services &s) -> QVariant {
        return s.mcp ? QVariant(s.mcp->isListening()) : QVariant();
    }, nullptr};
    t.entries["mcp.endpoint"] = {[](const Services &s) -> QVariant {
        return s.mcp ? QVariant(s.mcp->endpoint()) : QVariant();
    }, nullptr};
    t.entries["mcp.clientCommand"] = {[](const Services &s) -> QVariant {
        return s.mcp ? QVariant(mcpClientCommand(*s.mcp)) : QVariant();
    }, nullptr};
    t.entries["mcp.txState"] = {[](const Services &s) -> QVariant {
        return s.mcp ? QVariant(mcpTxLine(*s.mcp)) : QVariant();
    }, nullptr};
    // Which button the TX line shows: Re-arm while stopped, Stop while keyed.
    t.entries["mcp.txStopped"] = {[](const Services &s) -> QVariant {
        return s.mcp ? QVariant(mcpTx(*s.mcp) == McpTx::Stopped) : QVariant();
    }, nullptr};
    t.entries["mcp.txKeyed"] = {[](const Services &s) -> QVariant {
        if (!s.mcp) return {};
        const McpTx st = mcpTx(*s.mcp);
        return st == McpTx::Keying || st == McpTx::OnAir;
    }, nullptr};

    // The console badge's Stop: unkeys and blocks MCP transmit until re-armed.
    t.actions["mcp.stopTransmit"] = [](const Services &s, const QVariant &) -> QVariant {
        TxGuard *g = s.mcp ? s.mcp->txGuard() : nullptr;
        if (!g) return false;
        g->operatorStop();
        return true;
    };
    t.actions["mcp.rearm"] = [](const Services &s, const QVariant &) -> QVariant {
        TxGuard *g = s.mcp ? s.mcp->txGuard() : nullptr;
        if (!g) return false;
        g->rearm();
        return true;
    };
}

// The group a tool's switch sits under on the page; empty for stop_transmit,
// which has no switch.
QString groupName(const Tool &t)
{
    switch (t.kind) {
    case ToolKind::Read: return QStringLiteral("Read");
    case ToolKind::Control: return QStringLiteral("Control");
    case ToolKind::Transmit: return QStringLiteral("Transmit");
    case ToolKind::Stop: break;
    }
    return {};
}

// A tool's description cut to its first sentence, for one line under its
// switch.  The whole text is what the client reads.
QString firstSentence(const QString &description)
{
    const qsizetype end = description.indexOf(QLatin1String(". "));
    return end < 0 ? description : description.left(end + 1);
}

// The tool `name` when it has a switch, else null.
const Tool *switchedTool(const Services &s, const QString &name)
{
    if (!s.mcp) return nullptr;
    const Tool *t = s.mcp->registry().find(name);
    return t && McpServer::hasToolSwitch(*t) ? t : nullptr;
}

void registerTools(Table &t)
{
    // mcp.tool.<name>: that tool's switch.  Only tools with one: stop_transmit
    // and unknown names read as invalid and refuse a write.
    t.families["mcp.tool."] = {
        [](const Services &s, const QString &name) -> QVariant {
            return switchedTool(s, name) ? QVariant(s.mcp->toolEnabled(name)) : QVariant();
        },
        [](const Services &s, const QString &name, const QVariant &v) -> bool {
            if (!switchedTool(s, name) || v.typeId() != QMetaType::Bool) return false;
            return s.mcp->setToolEnabled(name, v.toBool());
        }};
    // The page's tool list, in the registry's order (grouped as the server
    // registers them): {name, title, group, description, on} for every tool
    // with a switch.  Read-only: it changes nothing.
    t.actions["mcp.tools"] = [](const Services &s, const QVariant &) -> QVariant {
        QVariantList out;
        if (!s.mcp) return out;
        for (const Tool &tool : s.mcp->registry().tools()) {
            if (!McpServer::hasToolSwitch(tool)) continue;
            QVariantMap m;
            m.insert(QStringLiteral("name"), tool.name);
            m.insert(QStringLiteral("title"), tool.title.isEmpty() ? tool.name : tool.title);
            m.insert(QStringLiteral("group"), groupName(tool));
            m.insert(QStringLiteral("description"), firstSentence(tool.description));
            m.insert(QStringLiteral("on"), s.mcp->toolEnabled(tool.name));
            out.append(m);
        }
        return out;
    };
}

} // namespace

void registerMcpPage(Table &t)
{
    registerSwitches(t);
    registerTools(t);
}

} // namespace lyra::bridge::settings_pages
