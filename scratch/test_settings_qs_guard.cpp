// Offline test for the native Settings pages' "qs:<path>" guard
// (src/bridge/settings_qs_guard.h): no mcp/ key can be written through it,
// spelled however QSettings would still file it under mcp/, the MCP access
// token cannot be read through it, and ordinary keys still can be.  Then
// checks settings_pages.cpp still asks the guard on both "qs:" paths, since
// that file needs the whole engine and cannot be linked here.
//   build: cmake --build build --target test_settings_qs_guard
//   run:   build/test_settings_qs_guard   (or ctest -R '^settings_qs_guard$')
#include "bridge/settings_qs_guard.h"

#include <QFile>
#include <QRegularExpression>

#include <cstdio>

using namespace lyra::bridge::settings_pages;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-64s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

int main()
{
    std::printf("writes\n");
    check("qs:mcp/allow_transmit is refused", !qsWritable(QStringLiteral("mcp/allow_transmit")));
    check("qs:mcp/enabled is refused", !qsWritable(QStringLiteral("mcp/enabled")));
    check("qs:mcp/token is refused", !qsWritable(QStringLiteral("mcp/token")));
    check("every other mcp/ key is refused too",
          !qsWritable(QStringLiteral("mcp/port")) && !qsWritable(QStringLiteral("mcp/tools/set_mox"))
              && !qsWritable(QStringLiteral("mcp")));
    check("... however it is spelled",
          !qsWritable(QStringLiteral("/mcp/allow_transmit")) && !qsWritable(QStringLiteral("mcp//enabled"))
              && !qsWritable(QStringLiteral("MCP/Allow_Transmit")) && !qsWritable(QStringLiteral("mcp\\token"))
              && !qsWritable(QStringLiteral("mcp/token/")) && !qsWritable(QStringLiteral("//mcp")));
    check("an ordinary key is writable", qsWritable(QStringLiteral("wx/enabled"))
                                             && qsWritable(QStringLiteral("spots/max")));
    check("a key that only starts with the letters mcp is writable",
          qsWritable(QStringLiteral("mcpx/a")) && qsWritable(QStringLiteral("ui/mcp/a")));
    check("an empty path is refused", !qsWritable(QString()) && !qsWritable(QStringLiteral("//")));

    std::printf("reads\n");
    check("qs:mcp/token is not readable", !qsReadable(QStringLiteral("mcp/token"))
                                              && !qsReadable(QStringLiteral("/MCP//Token/")));
    check("other keys stay readable", qsReadable(QStringLiteral("mcp/port")) && qsReadable(QStringLiteral("wx/enabled")));

    std::printf("settings_pages.cpp asks the guard\n");
    QFile f(QStringLiteral(LYRA_SOURCE_DIR "/src/bridge/settings_pages.cpp"));
    const bool opened = f.open(QIODevice::ReadOnly | QIODevice::Text);
    check("the source opens", opened);
    const QString src = QString::fromUtf8(f.readAll());
    check("the qs: read refuses what qsReadable refuses",
          src.contains(QRegularExpression(QStringLiteral(
              R"(key\.startsWith\(kQs\)\)\s*\{\s*const QString path = key\.mid\(kQs\.size\(\)\);[\s\S]{0,200}?if \(!qsReadable\(path\)\) return \{\};)"))));
    check("the qs: write refuses what qsWritable refuses",
          src.contains(QRegularExpression(QStringLiteral(
              R"(const QString path = key\.mid\(kQs\.size\(\)\);[\s\S]{0,200}?if \(path\.isEmpty\(\) \|\| !value\.isValid\(\) \|\| !qsWritable\(path\)\) return false;)"))));

    std::printf(g_failures ? "settings_qs_guard: %d FAILED\n" : "settings_qs_guard: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}
