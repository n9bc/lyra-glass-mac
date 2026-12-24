// Lyra — native Settings entries for the Profiles page (SettingsDialog::
// buildProfilesTab): the profile list and its actions, the quick edit of a
// stored profile, per-mode-family auto-recall, and each profile's companion
// app.  Same ProfileManager and CompanionLauncher calls as the classic tab.

#include "bridge/settings_pages_internal.h"

#include "prefs.h"
#include "profile/CompanionLauncher.h"
#include "profile/Profile.h"
#include "profile/ProfileManager.h"

#include <QVariantList>
#include <QVariantMap>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::profile::CompanionLauncher;
using lyra::profile::Profile;
using lyra::profile::ProfileManager;

QString str(const QVariant &arg, const char *key)
{
    return arg.toMap().value(QString::fromLatin1(key)).toString();
}

// The quick-edit fields (the classic "view & quick edit" box).
QVariantMap profileToMap(const Profile &p)
{
    return {{QStringLiteral("rxBandwidth"), p.rxBandwidth},
            {QStringLiteral("txBandwidth"), p.txBandwidth},
            {QStringLiteral("filterLow"), p.filterLow},
            {QStringLiteral("txFilterLow"), p.txFilterLow},
            {QStringLiteral("bwLocked"), p.bwLocked},
            {QStringLiteral("micSource"), p.micSource},
            {QStringLiteral("micGainDb"), p.micGainDb},
            {QStringLiteral("micBoost"), p.micBoost},
            {QStringLiteral("agcMode"), p.agcMode},
            {QStringLiteral("levelerOn"), p.levelerOn},
            {QStringLiteral("phrotEnabled"), p.phrotEnabled},
            {QStringLiteral("autoMuteOnTx"), p.autoMuteOnTx}};
}

// Writes only the quick-edit fields back over the stored record, clamped to
// the classic spin boxes' ranges; every other field is kept.
void applyEdits(Profile &p, const QVariantMap &m)
{
    p.rxBandwidth = qBound(0, m.value(QStringLiteral("rxBandwidth"), p.rxBandwidth).toInt(), 20000);
    p.txBandwidth = qBound(0, m.value(QStringLiteral("txBandwidth"), p.txBandwidth).toInt(), 20000);
    p.filterLow = qBound(0, m.value(QStringLiteral("filterLow"), p.filterLow).toInt(), 5000);
    p.txFilterLow = qBound(0, m.value(QStringLiteral("txFilterLow"), p.txFilterLow).toInt(), 5000);
    p.bwLocked = m.value(QStringLiteral("bwLocked"), p.bwLocked).toBool();
    if (p.bwLocked) p.txFilterLow = p.filterLow;   // the lock keeps the lows together
    const QString mic = m.value(QStringLiteral("micSource"), p.micSource).toString();
    if (lyra::ui::Prefs::micSourceTokens().contains(mic)) p.micSource = mic;
    p.micGainDb = qBound(-90.0, m.value(QStringLiteral("micGainDb"), p.micGainDb).toDouble(), 40.0);
    p.micBoost = m.value(QStringLiteral("micBoost"), p.micBoost).toBool();
    const QString agc = m.value(QStringLiteral("agcMode"), p.agcMode).toString();
    if (QStringList{"off", "fast", "med", "slow"}.contains(agc)) p.agcMode = agc;
    p.levelerOn = m.value(QStringLiteral("levelerOn"), p.levelerOn).toBool();
    p.phrotEnabled = m.value(QStringLiteral("phrotEnabled"), p.phrotEnabled).toBool();
    p.autoMuteOnTx = m.value(QStringLiteral("autoMuteOnTx"), p.autoMuteOnTx).toBool();
}

} // namespace

void registerProfilesPage(Table &t)
{
    // {names, active, default, modified, families, bindings{family: name}}
    t.entries["prof.state"] = {[](const Services &s) -> QVariant {
        if (!s.profiles) return {};
        QVariantMap bindings;
        const QStringList families = ProfileManager::modeFamilies();
        for (const QString &f : families) bindings.insert(f, s.profiles->modeBinding(f));
        return QVariantMap{{QStringLiteral("names"), s.profiles->names()},
                           {QStringLiteral("active"), s.profiles->activeName()},
                           {QStringLiteral("default"), s.profiles->defaultName()},
                           {QStringLiteral("modified"), s.profiles->isModified()},
                           {QStringLiteral("families"), families},
                           {QStringLiteral("bindings"), bindings}};
    }, nullptr};
    // [{token, label, enabled}] for the quick edit's mic source.
    t.entries["prof.micSources"] = {[](const Services &) -> QVariant {
        QVariantList out;
        for (const QString &tok : lyra::ui::Prefs::micSourceTokens())
            out.append(QVariantMap{{QStringLiteral("token"), tok},
                                   {QStringLiteral("label"), lyra::ui::Prefs::micSourceLabel(tok)},
                                   {QStringLiteral("enabled"), lyra::ui::Prefs::micSourceEnabled(tok)}});
        return out;
    }, nullptr};

    // Save with no active profile needs a name: the page asks, then saveAs.
    t.actions["prof.saveActive"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.profiles || s.profiles->activeName().isEmpty()) return false;
        s.profiles->saveActive();
        return true;
    };
    t.actions["prof.saveAs"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QString name = arg.toString().trimmed();
        if (!s.profiles || name.isEmpty()) return false;
        s.profiles->saveAs(name);
        return true;
    };
    // False while transmitting (profiles can't switch mid-TX).
    t.actions["prof.load"] = [](const Services &s, const QVariant &arg) -> QVariant {
        return s.profiles && !arg.toString().isEmpty() && s.profiles->loadByUser(arg.toString());
    };
    // {old, new}; the companion-app binding moves with the profile.
    t.actions["prof.rename"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QString from = str(arg, "old");
        const QString to = str(arg, "new").trimmed();
        if (!s.profiles || from.isEmpty() || to.isEmpty() || to == from) return false;
        s.profiles->rename(from, to);
        if (s.companion) s.companion->renameBinding(from, to);
        return true;
    };
    // The page confirms first; the companion binding goes too.
    t.actions["prof.remove"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QString name = arg.toString();
        if (!s.profiles || name.isEmpty()) return false;
        s.profiles->remove(name);
        if (s.companion) s.companion->removeBinding(name);
        return true;
    };
    t.actions["prof.setDefault"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.profiles || arg.toString().isEmpty()) return false;
        s.profiles->setDefault(arg.toString());
        return true;
    };
    // {family, name}; an empty name unbinds.
    t.actions["prof.bind"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QString family = str(arg, "family");
        const QString name = str(arg, "name");
        if (!s.profiles || !ProfileManager::modeFamilies().contains(family)) return false;
        if (name.isEmpty()) s.profiles->unbindMode(family);
        else s.profiles->bindMode(family, name);
        return true;
    };

    // The stored profile's quick-edit fields, without applying anything live.
    t.actions["prof.get"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.profiles) return {};
        const Profile p = s.profiles->storedProfile(arg.toString());
        return p.name.isEmpty() ? QVariant() : QVariant(profileToMap(p));
    };
    // {name, fields}: edits the SAVED profile only (Load applies it live).
    t.actions["prof.update"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.profiles) return false;
        const QVariantMap m = arg.toMap();
        Profile p = s.profiles->storedProfile(m.value(QStringLiteral("name")).toString());
        if (p.name.isEmpty()) return false;   // profile vanished
        applyEdits(p, m.value(QStringLiteral("fields")).toMap());
        s.profiles->updateStoredProfile(p);
        return true;
    };

    // Companion app per profile.
    t.actions["comp.get"] = [](const Services &s, const QVariant &arg) -> QVariant {
        if (!s.companion || arg.toString().isEmpty()) return {};
        const CompanionLauncher::Config c = s.companion->config(arg.toString());
        return QVariantMap{{QStringLiteral("enabled"), c.enabled},
                           {QStringLiteral("name"), c.name},
                           {QStringLiteral("command"), c.command},
                           {QStringLiteral("args"), c.args},
                           {QStringLiteral("delayMs"), c.delayMs}};
    };
    // {profile, config}
    t.actions["comp.set"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QVariantMap m = arg.toMap();
        const QString profile = m.value(QStringLiteral("profile")).toString();
        if (!s.companion || profile.isEmpty()) return false;
        const QVariantMap c = m.value(QStringLiteral("config")).toMap();
        CompanionLauncher::Config cfg;
        cfg.enabled = c.value(QStringLiteral("enabled")).toBool();
        cfg.name = c.value(QStringLiteral("name")).toString().trimmed();
        cfg.command = c.value(QStringLiteral("command")).toString().trimmed();
        cfg.args = c.value(QStringLiteral("args")).toString().trimmed();
        cfg.delayMs = qBound(0, c.value(QStringLiteral("delayMs")).toInt(), 60000);
        s.companion->setConfig(profile, cfg);
        return true;
    };
    t.actions["comp.test"] = [](const Services &s, const QVariant &arg) -> QVariant {
        const QString cmd = str(arg, "command").trimmed();
        if (!s.companion || cmd.isEmpty()) return false;
        return s.companion->testLaunch(cmd, str(arg, "args").trimmed());
    };
}

} // namespace lyra::bridge::settings_pages
