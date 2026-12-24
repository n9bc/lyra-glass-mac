// Lyra — which QSettings paths the native Settings pages may reach through
// their general "qs:<path>" key (settings_pages.h).
//
// The MCP server's keys are kept out of it: "mcp/" is written only through
// the MCP page's own entries (settings_page_mcp.cpp), which go through
// McpServer's setters, so turning MCP transmit on always asks first and
// reaches the guard at once.  Through "qs:" a page could otherwise set
// mcp/allow_transmit or mcp/enabled behind the server's back (taking effect
// at the next launch), or read the access token.  So no "mcp/" path is
// writable, and mcp/token is not readable either.
//
// Paths are compared as QSettings files them: "\" taken as "/", runs of "/"
// collapsed, leading and trailing "/" dropped, and case ignored, so
// "/MCP//allow_transmit" is caught like "mcp/allow_transmit".  Qt Core only.

#pragma once

#include <QString>

namespace lyra::bridge::settings_pages {

// The path as QSettings would file it, lower-cased, for the checks below.
inline QString normalizedQsPath(const QString &path)
{
    QString out;
    out.reserve(path.size());
    for (QChar c : path) {
        if (c == QLatin1Char('\\')) c = QLatin1Char('/');
        if (c == QLatin1Char('/') && (out.isEmpty() || out.endsWith(QLatin1Char('/')))) continue;
        out += c.toLower();
    }
    while (out.endsWith(QLatin1Char('/'))) out.chop(1);
    return out;
}

// The MCP server's group, or a key inside it.
inline bool isMcpQsPath(const QString &path)
{
    const QString p = normalizedQsPath(path);
    return p == QLatin1String("mcp") || p.startsWith(QLatin1String("mcp/"));
}

// "qs:<path>" may write this path.
inline bool qsWritable(const QString &path)
{
    return !normalizedQsPath(path).isEmpty() && !isMcpQsPath(path);
}

// "qs:<path>" may read this path: everything but the MCP access token.
inline bool qsReadable(const QString &path)
{
    return normalizedQsPath(path) != QLatin1String("mcp/token");
}

} // namespace lyra::bridge::settings_pages
