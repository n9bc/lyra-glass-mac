// The launch step that selects a radio (rig::registry::seedFromLegacyRadio).
// An unselected radio has an unknown family, which leaves its filter board off.
#include "rig/RigRegistry.h"

#include <QCoreApplication>
#include <QSettings>
#include <QTemporaryDir>
#include <cstdio>

namespace reg = lyra::rig::registry;

static int failures = 0;
static void check(bool ok, const char *what)
{
    std::printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) ++failures;
}

static void remember(const char *mac)
{
    QSettings s;
    s.setValue("lastRadio/mac", QString::fromLatin1(mac));
    s.setValue("lastRadio/boardName", QStringLiteral("HermesLite"));
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    QTemporaryDir dir;
    // Never the real settings: an INI file in a folder that goes away.
    QCoreApplication::setOrganizationName(QStringLiteral("lyra-test"));
    QCoreApplication::setApplicationName(QStringLiteral("rig-seed"));
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, dir.path());

    const char *hl2 = "00:11:22:33:44:55", *other = "00:11:22:33:44:66";
    const auto family = lyra::rig::RadioFamily::Hl2;

    check(reg::seedFromLegacyRadio().isEmpty(), "nothing remembered, nothing selected");

    remember(hl2);
    check(reg::seedFromLegacyRadio() == reg::rigIdForMac(hl2), "an empty registry is seeded and selected");

    QSettings().clear();
    remember(hl2);
    reg::ensureRig(hl2, family, QString(), QString());
    reg::seedFromLegacyRadio();
    check(reg::activeRigId() == reg::rigIdForMac(hl2), "a radio recorded by its first connect is selected");
    check(reg::rig(reg::activeRigId()).family == family, "and its family is known");

    reg::ensureRig(other, family, QString(), QString());
    reg::setActiveRigId(reg::rigIdForMac(other));
    reg::seedFromLegacyRadio();
    check(reg::activeRigId() == reg::rigIdForMac(other), "the operator's choice is kept");

    QSettings().clear();
    remember(hl2);
    reg::ensureRig(other, family, QString(), QString());
    check(reg::seedFromLegacyRadio().isEmpty() && reg::activeRigId().isEmpty(), "an unrelated radio is not selected");
    return failures ? 1 : 0;
}
