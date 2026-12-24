// The sets of CW macros (src/CwMacroModel, the real one, on stand-ins for the radio and the
// prefs): the operator's one bank becomes the first set untouched, an older build still finds a
// bank in cw/macros, an older backup becomes a set of its own, unreadable data is kept, and
// changing sets never sends anything.  And {LOG} logs a contact only when its macro was sent.
// The settings go to a throwaway folder.  No radio.
//   run: ctest -R '^cw_macro_sets$'
#include "CwMacroModel.h"

#include "backup.h"
#include "hl2_stream.h"
#include "prefs.h"

#include <QCoreApplication>
#include <QEventLoop>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QTemporaryDir>
#include <QTimer>

#include <cstdio>

using lyra::ui::CwMacroModel;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-74s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

namespace {

const QString kBank = QStringLiteral("cw/macros");
const QString kSets = QStringLiteral("cw/macroSets");

// What Lyra wrote before there were sets, in its own order and with a gap in the F-keys.
const QByteArray kOwners =
    R"([{"fkey":1,"name":"CQ","text":"CQ DE {MYCALL}","user":false},)"
    R"({"fkey":12,"name":"Ragchew ü","text":"RIG {RIG} = ANT {ANT}","user":true},)"
    R"({"fkey":0,"name":"No key","text":"{CALL} {LOG}","user":true},)"
    R"({"fkey":2,"name":"","text":"73","user":false}])";

struct Shack {
    lyra::ui::Prefs prefs;
    lyra::ipc::HL2Stream stream;
    CwMacroModel m{&prefs, &stream};

    QStringList names() const
    {
        QStringList out;
        for (const QVariant &s : m.macroSets()) out << s.toMap()["name"].toString();
        return out;
    }
    QString text(int i) const { return m.macros().value(i).toMap()["text"].toString(); }
};

void clean(const QByteArray &bank = {})
{
    QSettings s;
    s.clear();
    if (!bank.isEmpty()) s.setValue(kBank, bank);
}

QByteArray stored(const QString &key) { return QSettings().value(key).toByteArray(); }

// A bank as an older build reads it and writes it back.
QJsonArray olderBuild(const QByteArray &raw)
{
    QJsonArray out;
    for (const QJsonValue &v : QJsonDocument::fromJson(raw).array()) {
        const QJsonObject o = v.toObject();
        out.append(QJsonObject{{"name", o["name"].toString()}, {"text", o["text"].toString()},
                               {"fkey", o["fkey"].toInt()}, {"user", o["user"].toBool()}});
    }
    return out;
}

QByteArray compact(const QJsonArray &a) { return QJsonDocument(a).toJson(QJsonDocument::Compact); }

QByteArray bankOf(const CwMacroModel &m)
{
    QJsonArray out;
    for (const QVariant &v : m.macros()) {
        const QVariantMap o = v.toMap();
        out.append(QJsonObject{{"name", o["name"].toString()}, {"text", o["text"].toString()},
                               {"fkey", o["fkey"].toInt()}, {"user", o["user"].toBool()}});
    }
    return compact(out);
}

int unreadable()
{
    QSettings s;
    s.beginGroup(QStringLiteral("cw/unreadable"));
    return static_cast<int>(s.allKeys().size());
}

void conversion()
{
    std::puts("the first run with sets");
    clean(kOwners);
    {
        Shack k;
        check("the bank is the only set, and in use", k.names() == QStringList{"Set 1"} && k.m.setIndex() == 0);
        check("every macro, name, F-key and place is the same", bankOf(k.m) == kOwners);
    }
    check("nothing was written", stored(kBank) == kOwners && !QSettings().contains(kSets));
    {
        Shack k;
        k.m.setMacro(0, "CQ", "CQ CQ");
    }
    check("with one set, an edit is written as before",
          stored(kBank) == QByteArray(kOwners).replace("CQ DE {MYCALL}", "CQ CQ") && !QSettings().contains(kSets));

    clean();
    {
        Shack k;
        check("a new operator gets the usual eight", k.m.macros().size() == 8 && k.names().size() == 1);
    }
    check("which are saved, as before", olderBuild(stored(kBank)).size() == 8 && !QSettings().contains(kSets));
}

void roundTrip()
{
    std::puts("several sets");
    clean(kOwners);
    QString id;
    {
        Shack k;
        k.m.addToken("RIG", "HL2");
        k.m.setSerial(41);
        k.m.setHisCall("K1ABC");
        id = k.m.setId();
        check("a copy is added and used", k.m.addSet("Copy", "copy").isEmpty() && k.m.setIndex() == 1);
        check("it holds the same macros", bankOf(k.m) == kOwners);
        k.m.setMacro(0, "CQ", "COPY CQ");
        check("a blank one is added", k.m.addSet("  Blank \n one ", "blank").isEmpty() && k.m.macros().isEmpty());
        check("its name is tidied", k.names().value(2) == "Blank one");
        check("tokens, the serial number and the contact are shared",
              k.m.tokens().size() == 1 && k.m.serial() == 41 && k.m.hisCall() == "K1ABC");
        check("back to the first", k.m.useSet(0).isEmpty() && bankOf(k.m) == kOwners && k.m.setId() == id);
        k.m.useSet(1);
        check("nothing was sent or stopped", k.stream.sent.isEmpty() && k.stream.aborts == 0);
    }
    {
        Shack k;
        check("all come back, in order, with the same one in use",
              k.names() == QStringList({"Set 1", "Copy", "Blank one"}) && k.m.setIndex() == 1);
        check("each with its own macros", k.text(0) == "COPY CQ" && k.m.useSet(0).isEmpty() && bankOf(k.m) == kOwners);
        check("and the same id", k.m.setId() == id);
        k.m.useSet(2);
    }
    {
        Shack k;
        check("a blank set stays blank after a restart", k.m.setIndex() == 2 && k.m.macros().isEmpty());
        k.m.addMacro("New", "TEST");
        check("and can be filled", bankOf(k.m).contains("TEST"));
    }

    std::puts("names");
    Shack k;
    check("an empty name is refused", !k.m.addSet("   ", "blank").isEmpty());
    check("so is one that is taken, whatever its case", !k.m.addSet("COPY", "blank").isEmpty());
    check("so is one that is too long", !k.m.addSet(QString(25, 'x'), "blank").isEmpty());
    check("and an unknown kind", !k.m.addSet("Fine", "nonsense").isEmpty());
    check("nothing was added", k.names().size() == 3);
    check("a set can be renamed", k.m.renameSet(1, " CWT ").isEmpty() && k.names().value(1) == "CWT");
    check("and keep its own name in another case", k.m.renameSet(1, "cwt").isEmpty());
    check("but not take another's", !k.m.renameSet(1, "set 1").isEmpty() && k.names().value(1) == "cwt");
    check("a free name is offered", k.m.freeSetName("CWT") == "CWT 2" && k.m.freeSetName("Contest") == "Contest");
    k.m.addSet(QString(24, 'y'), "blank");
    const QString offered = k.m.freeSetName(QString(24, 'y'));
    check("no longer than a name may be", offered.size() == 24 && offered.endsWith(" 2"));
    check("a set that is not there is refused",
          !k.m.useSet(9).isEmpty() && !k.m.renameSet(-1, "x").isEmpty() && !k.m.removeSet(9).isEmpty());
}

void removal()
{
    std::puts("deleting");
    clean(kOwners);
    {
        Shack k;
        check("the last set stays", !k.m.removeSet(0).isEmpty() && bankOf(k.m) == kOwners);
        k.m.addSet("B", "contest");
        k.m.addSet("C", "blank");
        k.m.useSet(1);
        check("one before the set in use goes, and that one stays in use",
              k.m.removeSet(0).isEmpty() && k.m.setIndex() == 0 && k.text(0).startsWith("CQ TEST"));
        k.m.removeSet(0);
        check("with the set in use gone, the next is used", k.names() == QStringList{"C"} && k.m.macros().isEmpty());
    }
    check("the deleted macros are gone from the settings", !stored(kSets).contains("CQ TEST"));
}

void olderBuildFallback()
{
    std::puts("back to an older build and again to this one");
    clean(kOwners);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
    }
    check("it finds the set in use", olderBuild(stored(kBank)).at(0).toObject()["text"].toString().startsWith("CQ TEST"));
    {
        Shack k;
        k.m.useSet(0);
        k.m.addSet("Blank", "blank");
    }
    check("with a blank set in use, the one used before", compact(olderBuild(stored(kBank))) == kOwners);

    // The older build changes a macro and saves the bank in its own way.
    QJsonArray bank = olderBuild(stored(kBank));
    bank.append(QJsonObject{{"name", "Added"}, {"text", "HI"}, {"fkey", 3}, {"user", true}});
    QSettings().setValue(kBank, compact(bank));
    {
        Shack k;
        check("what it changed is in the set it showed", k.m.useSet(0).isEmpty() && bankOf(k.m) == compact(bank));
        check("the blank set and the others are as they were",
              k.names() == QStringList({"Set 1", "Contest", "Blank", "Set 1 earlier"}));
        k.m.useSet(3);
        check("and what it replaced is kept beside it", bankOf(k.m) == kOwners);
    }
    {
        Shack k;
        check("only once", k.names().size() == 4);
    }
}

void damaged()
{
    std::puts("damaged data");
    clean("[{\"name\":\"CQ\",\"te");
    {
        Shack k;
        check("an unreadable bank gives the usual eight", k.m.macros().size() == 8);
    }
    check("and is kept", unreadable() == 1
          && stored("cw/unreadable/macros-1") == QByteArray("[{\"name\":\"CQ\",\"te"));

    clean(kOwners);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
        k.m.useSet(0);
    }
    const QByteArray good = stored(kSets);
    QSettings().setValue(kBank, QByteArray("garbage"));
    {
        Shack k;
        check("with the bank unreadable, the sets still hold it all", k.names().size() == 2 && bankOf(k.m) == kOwners);
    }
    check("and the bank is put right", compact(olderBuild(stored(kBank))) == kOwners && unreadable() == 1);

    QSettings().setValue(kSets, good.left(good.size() / 2));
    {
        Shack k;
        check("with the sets unreadable, the bank is the first set", k.names().size() == 1 && bankOf(k.m) == kOwners);
    }
    check("and the sets are kept as they were found", stored("cw/unreadable/macroSets-1") == good.left(good.size() / 2));

    // One bad set of two.
    QJsonObject o = QJsonDocument::fromJson(good).object();
    QJsonArray sets = o["sets"].toArray();
    sets[1] = QJsonObject{{"id", "x"}, {"name", "Contest"}, {"macros", 7}};
    o["sets"] = sets;
    const QByteArray halfBad = QJsonDocument(o).toJson(QJsonDocument::Compact);
    QSettings().setValue(kSets, halfBad);
    {
        Shack k;
        check("a bad set does not take the good one with it", k.names() == QStringList{"Set 1"} && bankOf(k.m) == kOwners);
    }
    check("and is kept beside the earlier one", stored("cw/unreadable/macroSets-2") == halfBad);
    {
        Shack k;
        (void)k;
    }
    check("nothing more is kept once it is put right", unreadable() == 3);
}

void sending()
{
    std::puts("sending");
    clean(kOwners);
    Shack k;
    k.m.addSet("Contest", "contest");
    check("a change of set sends nothing", k.stream.sent.isEmpty());
    k.m.sendByFkey(1);
    check("an F-key sends from the set in use", k.stream.sent == QStringList{"CQ TEST N0CALL"});
    check("with no restore waiting, macros can be edited meanwhile", k.m.editRefusal().isEmpty());
    check("a set can't be changed while a macro is going out",
          !k.m.setRefusal().isEmpty() && !k.m.useSet(0).isEmpty() && k.m.setIndex() == 1);
    check("nor one added, nor that one deleted",
          !k.m.addSet("X", "blank").isEmpty() && !k.m.removeSet(1).isEmpty() && k.names().size() == 2);
    check("which stops nothing", k.stream.aborts == 0 && k.stream.sent.size() == 1 && k.m.sendingIndex() == 0);
    k.m.stop();
    k.stream.busy = true;
    check("nor while the keyer still sends after the highlight has gone", !k.m.useSet(0).isEmpty());
    k.stream.busy = false;
    check("then it can", k.m.setRefusal().isEmpty() && k.m.useSet(0).isEmpty());
    k.m.sendIndex(3);
    check("and the first set sends as before", k.stream.sent.last() == "73");
}

void logging()
{
    std::puts("{LOG}");
    using lyra::engine::txrules::Refusal;
    clean(R"([{"name":"TU","text":"TU {LOG}","fkey":1},{"name":"Log","text":" {log} ","fkey":2}])");
    Shack k;
    int logged = 0, lit = 0;
    QObject::connect(&k.m, &CwMacroModel::logQsoRequested, [&] { ++logged; });
    QObject::connect(&k.m, &CwMacroModel::sendingChanged, [&] { ++lit; });

    k.m.sendIndex(0);
    check("a macro that is sent lights up and logs the contact",
          k.stream.sent.size() == 1 && logged == 1 && k.m.sendingIndex() == 0);
    k.m.stop();
    lit = 0;
    k.stream.cw = false;
    k.m.sendIndex(0);
    check("outside CW it does neither", k.stream.sent.size() == 1 && logged == 1 && lit == 0);
    k.stream.cw = true;
    for (Refusal r : {Refusal::TxOff, Refusal::BandReplay, Refusal::TxInhibit}) {
        k.stream.refusal = r;
        k.m.sendByFkey(1);
    }
    check("nor when the key-down gate refuses", k.stream.sent.size() == 1 && logged == 1 && lit == 0);
    check("which still hears of each, to tell the operator", k.stream.asked == 5);
    check("and the sets can be changed at once", k.m.setRefusal().isEmpty());
    k.m.sendIndex(1);
    check("a macro that is only {LOG} logs all the same", logged == 2 && lit == 0 && k.stream.asked == 5);
    k.stream.refusal = Refusal::None;
    k.m.sendIndex(0);
    check("and sending again logs again", k.stream.sent.size() == 2 && logged == 3);

    k.m.stop();
    lit = 0;
    k.stream.stopText = "Stopped: SWR 5.2:1. Check the antenna, then key again.";
    k.m.sendIndex(0);
    check("nor while CW is stopped, which the gate doesn't say",
          k.stream.sent.size() == 2 && logged == 3 && lit == 0);
    check("nor is it taken as sent", !k.m.cwTaken());
    k.stream.stopText.clear();
    k.stream.blocksAfter = true;
    k.m.sendIndex(0);
    check("nor when the text itself brings out a key that is still down",
          k.stream.sent.size() == 2 && logged == 3 && lit == 0 && !k.m.cwTaken());
    k.stream.blocksAfter = false;
    k.stream.refusal = Refusal::None;
    k.m.sendIndex(0);
    check("and the next one that goes out is logged again",
          k.stream.sent.size() == 3 && logged == 4 && k.m.cwTaken());
    k.stream.cw = false;
    check("outside CW nothing is taken", !k.m.cwTaken());
    k.stream.cw = true;

    k.m.addMacro("Call", "{CALL} {LOG}");
    k.m.stop();
    lit = 0;
    const int asked = k.stream.asked;
    k.m.sendIndex(2);
    check("a macro whose tokens are all blank sends nothing and logs nothing",
          k.stream.sent.size() == 3 && logged == 4 && lit == 0 && k.stream.asked == asked);
    k.m.setHisCall("k1abc");
    k.m.sendIndex(2);
    check("with the call there, it does both", k.stream.sent.last().trimmed() == "K1ABC" && logged == 5);
}

void readyMade()
{
    std::puts("the ready-made sets");
    clean(kOwners);
    Shack k;
    k.m.addToken("me", "PAT");
    const QStringList kinds{"everyday", "contest", "cwt"};
    for (const QString &kind : kinds) {
        k.m.addSet(kind, kind);
        QList<int> keys;
        bool filled = true;
        for (const QVariant &v : k.m.macros()) {
            const QVariantMap m = v.toMap();
            keys << m["fkey"].toInt();
            filled = filled && !m["name"].toString().isEmpty() && !m["preview"].toString().contains('{');
        }
        check(qPrintable(kind + ": F1 to F8, and no {token} left to key as letters"),
              keys == QList<int>({1, 2, 3, 4, 5, 6, 7, 8}) && filled);
    }
    QStringList tokens;
    for (const QVariant &t : k.m.tokens()) tokens << t.toMap()["name"].toString() + "=" + t.toMap()["value"].toString();
    check("the operator's own facts are blank tokens to fill in; one already there is used",
          tokens == QStringList({"me=PAT", "QTH=", "CWOPS="}));
    k.m.setToken(2, "CWOPS", "1234");
    k.m.setHisCall("k1abc");
    k.m.sendByFkey(2);
    check("the CWT exchange is the name and the number", k.stream.sent.last() == "K1ABC PAT 1234");
}

void backups()
{
    std::puts("backups");
    QTemporaryDir dir;
    const QString file = dir.filePath("b.lyra");
    clean(kOwners);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
    }
    check("the sets belong to the CW section", lyra::backup::sectionForKey(kSets) == "cw");
    check("a backup is written", lyra::backup::exportToFile(file, "t", false));
    clean();
    lyra::backup::restoreFromFile(file, {"cw"}, nullptr);
    Shack k;
    check("and brings back every set", k.names() == QStringList({"Set 1", "Contest"}) && k.m.setIndex() == 1
          && k.m.useSet(0).isEmpty() && bankOf(k.m) == kOwners);
}

// A backup from before there were sets has only the bank.
void olderBackups()
{
    std::puts("a backup from before there were sets");
    QTemporaryDir dir;
    const QString file = dir.filePath("old.lyra");
    // Much like the operator's bank now, as an earlier state of it would be.
    const QByteArray old = QByteArray(kOwners).replace("\"73\"", "\"73 ES GL\"");
    clean(old);
    lyra::backup::exportToFile(file, "t", false);
    clean(kOwners);
    QByteArray copy;
    {
        Shack k;
        k.m.addSet("CWT", "copy");
        k.m.setMacro(0, "CQ", "CQ CWT");
        copy = bankOf(k.m);
    }
    lyra::backup::restoreFromFile(file, {"cw"}, nullptr);
    {
        Shack k;
        check("its macros are a set of their own, in use",
              k.names() == QStringList({"Set 1", "CWT", "Restored"}) && k.m.setIndex() == 2 && bankOf(k.m) == old);
        k.m.useSet(0);
        check("the first set is as it was", bankOf(k.m) == kOwners);
        k.m.useSet(1);
        check("and so is the one that was in use", bankOf(k.m) == copy);
    }
    lyra::backup::restoreFromFile(file, {"cw"}, nullptr);
    {
        Shack k;
        check("restored again, nothing is added", k.names().size() == 3 && k.m.setIndex() == 1 && bankOf(k.m) == copy);
        k.m.useSet(2);
        k.m.setMacro(0, "CQ", "EDITED");
    }
    lyra::backup::restoreFromFile(file, {"cw"}, nullptr);
    {
        Shack k;
        check("unless that set was changed since; then the name is a free one",
              k.names().value(3) == "Restored 2" && bankOf(k.m) == old && k.m.useSet(2).isEmpty() && k.text(0) == "EDITED");
    }

    std::puts("what an older build changed or deleted can't be told from such a backup");
    clean(kOwners);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
    }
    QJsonArray bank = olderBuild(stored(kBank));
    bank.removeAt(3);
    QSettings().setValue(kBank, compact(bank));
    {
        Shack k;
        check("it is a set of its own too, in use", k.names().value(2) == "Restored" && bankOf(k.m) == compact(bank));
        k.m.useSet(1);
        check("and the set it was has all its macros", k.m.macros().size() == 8 && k.names().size() == 3);
    }

    std::puts("Lyra ends between writing the sets and the bank");
    clean(kOwners);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
    }
    QSettings().setValue(kBank, kOwners);
    {
        Shack k;
        check("the first set added is there, and nothing else",
              k.names() == QStringList({"Set 1", "Contest"}) && k.m.setIndex() == 1 && k.text(0).startsWith("CQ TEST")
              && k.m.useSet(0).isEmpty() && bankOf(k.m) == kOwners);
    }
    const QByteArray before = stored(kBank);
    {
        Shack k;
        k.m.setMacro(0, "CQ", "NEW");
    }
    QSettings().setValue(kBank, before);
    {
        Shack k;
        check("and so is an edit", k.text(0) == "NEW" && k.names().size() == 2);
    }
}

// The bank holds a set that can't be read from the sets.
void bankOfALostSet()
{
    std::puts("the set in use can't be read, but the bank holds it");
    clean(kOwners);
    QByteArray contest;
    {
        Shack k;
        k.m.addSet("Contest", "contest");
        contest = bankOf(k.m);
    }
    QJsonObject o = QJsonDocument::fromJson(stored(kSets)).object();
    QJsonArray sets = o["sets"].toArray();
    QJsonObject lost = sets[1].toObject();
    lost["macros"] = 7;
    sets[1] = lost;
    o["sets"] = sets;
    QSettings().setValue(kSets, QJsonDocument(o).toJson(QJsonDocument::Compact));
    for (int run = 0; run < 2; ++run) {
        Shack k;
        check(run ? "and stay after a restart" : "its macros come back from the bank, in use",
              k.names() == QStringList({"Set 1", "Restored"}) && k.m.setIndex() == 1 && bankOf(k.m) == contest);
        k.m.useSet(0);
        check("beside the other set", bankOf(k.m) == kOwners);
        k.m.useSet(1);
    }
}

void spin(int ms)
{
    QEventLoop loop;
    QTimer::singleShot(ms, &loop, &QEventLoop::quit);
    loop.exec();
}

// The Settings page restores, then tells the model (settings_page_backup.cpp).
void restoreWhileRunning()
{
    std::puts("a backup restored while Lyra runs");
    QTemporaryDir dir;
    const QString file = dir.filePath("new.lyra"), old = dir.filePath("old.lyra");
    clean(kOwners);
    lyra::backup::exportToFile(old, "t", false);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
        k.m.addToken("RIG", "HL2");
        k.m.setSerial(41);
        k.m.setTypeAhead(true);
    }
    lyra::backup::exportToFile(file, "t", false);

    clean("[{\"name\":\"Now\",\"text\":\"NOW\",\"fkey\":1,\"user\":true}]");
    {
        Shack k;
        QStringList told;
        QObject::connect(&k.m, &CwMacroModel::macrosChanged, [&] { told << "macros"; });
        QObject::connect(&k.m, &CwMacroModel::tokensChanged, [&] { told << "tokens"; });
        QObject::connect(&k.m, &CwMacroModel::serialChanged, [&] { told << "serial"; });
        QObject::connect(&k.m, &CwMacroModel::typeAheadChanged, [&] { told << "typeAhead"; });
        QObject::connect(&k.m, &CwMacroModel::setsChanged, [&] { told << "sets"; });
        const int loads = k.m.loads();
        lyra::backup::restoreFromFile(file, {"cw"}, nullptr);
        k.m.reloadRestored();
        check("its sets are there at once",
              k.names() == QStringList({"Set 1", "Contest"}) && k.m.setIndex() == 1 && k.text(0).startsWith("CQ TEST"));
        check("with its tokens, serial number and way of sending",
              k.m.tokens().size() == 1 && k.m.serial() == 41 && k.m.typeAhead());
        told.sort();
        check("the console is told of each", told == QStringList({"macros", "serial", "sets", "tokens", "typeAhead"}));
        check("and that the macros were read again", k.m.loads() == loads + 1);
        check("nothing was sent or stopped", k.stream.sent.isEmpty() && k.stream.aborts == 0);
        k.m.setMacro(0, "CQ", "EDITED");
    }
    {
        Shack k;
        check("the next edit is saved among the restored ones",
              k.names().size() == 2 && k.text(0) == "EDITED" && k.m.useSet(0).isEmpty() && bankOf(k.m) == kOwners);
    }

    std::puts("while CW is going out");
    for (const bool macro : {true, false}) {
        clean("[{\"name\":\"Now\",\"text\":\"NOW\",\"fkey\":1,\"user\":true}]");
        Shack k;
        if (macro) k.m.sendIndex(0);
        k.stream.busy = true;
        lyra::backup::restoreFromFile(file, {"cw"}, nullptr);
        const QByteArray bank = stored(kBank), sets = stored(kSets), tokens = stored("cw/tokens");
        k.m.reloadRestored();
        spin(300);
        check("nothing changes until it has ended", k.text(0) == "NOW" && k.names().size() == 1 && k.stream.aborts == 0);
        k.m.setMacro(0, "Now", "LATE");
        k.m.addToken("X", "Y");
        k.m.setSerial(7);
        k.m.setTypeAhead(false);
        k.m.addMacro("Late", "LATE");
        k.m.bumpSerial(1);
        const QString why = k.m.editRefusal();
        check("an edit is refused, with the reason", why == "Wait for the CW to end." && k.text(0) == "NOW"
              && k.m.macros().size() == 1 && k.m.tokens().isEmpty() && k.m.serial() == 1 && !k.m.typeAhead());
        check("so is a new name for the set", k.m.renameSet(0, "Late") == why && k.names() == QStringList{"Set 1"});
        k.m.removeMacro(0);
        check("and a deletion", k.m.macros().size() == 1);
        check("and nothing is written over what was restored",
              stored(kBank) == bank && stored(kSets) == sets && stored("cw/tokens") == tokens
              && QSettings().value("cw/serial").toInt() == 41 && QSettings().value("cw/typeAhead").toBool());
        if (macro) k.m.stop();
        k.stream.busy = false;
        check("also in the moment before they are read",
              k.m.editRefusal() == why && k.m.setRefusal() == why && k.m.addSet("Late", "blank") == why);
        spin(300);
        check("then edits are taken again", k.m.editRefusal().isEmpty() && k.m.setRefusal().isEmpty());
        check("then the restored ones are in use",
              k.names() == QStringList({"Set 1", "Contest"}) && k.text(0).startsWith("CQ TEST")
              && k.m.tokens().size() == 1 && k.m.serial() == 41 && k.m.typeAhead());
        k.m.setSerial(42);
        check("and changes are saved again", QSettings().value("cw/serial").toInt() == 42);
    }

    std::puts("a backup from before there were sets");
    clean(kOwners);
    {
        Shack k;
        k.m.addSet("Contest", "contest");
        lyra::backup::restoreFromFile(old, {"cw"}, nullptr);
        k.m.reloadRestored();
        check("that equals a set puts that one in use, and adds none",
              k.names() == QStringList({"Set 1", "Contest"}) && k.m.setIndex() == 0 && bankOf(k.m) == kOwners);
    }
    {
        Shack k;
        check("also after a restart", k.names().size() == 2 && k.m.setIndex() == 0);
        k.m.addSet("Copy", "copy");
        lyra::backup::restoreFromFile(old, {"cw"}, nullptr);
        k.m.reloadRestored();
        check("the one in use stays, when it is equal too", k.names().size() == 3 && k.m.setIndex() == 2);
        k.m.setMacro(0, "CQ", "OTHER");
        k.m.removeSet(0);
        lyra::backup::restoreFromFile(old, {"cw"}, nullptr);
        k.m.reloadRestored();
        check("and one that equals none is a set of its own, in use",
              k.names() == QStringList({"Contest", "Copy", "Restored"}) && k.m.setIndex() == 2 && bankOf(k.m) == kOwners);
    }

    std::puts("a backup with only the first set");
    clean(kOwners);
    {
        Shack k;
        QSettings().remove(kSets);
        k.m.reloadRestored();
        k.m.setMacro(0, "CQ", "X");
        check("is kept as before there were sets", !QSettings().contains(kSets));
    }
}

}  // namespace

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    QTemporaryDir tmp;
    QSettings::setDefaultFormat(QSettings::IniFormat);
    QSettings::setPath(QSettings::IniFormat, QSettings::UserScope, tmp.path());
    QSettings::setPath(QSettings::IniFormat, QSettings::SystemScope, tmp.path());
    QCoreApplication::setOrganizationName("LyraTest-CwMacroSets");
    QCoreApplication::setApplicationName("test");
    if (!tmp.isValid() || !QSettings().fileName().startsWith(tmp.path())) return 2;

    conversion();
    roundTrip();
    removal();
    olderBuildFallback();
    damaged();
    sending();
    logging();
    readyMade();
    backups();
    olderBackups();
    bankOfALostSet();
    restoreWhileRunning();

    std::printf("%s\n", g_failures ? "FAILED" : "all pass");
    return g_failures ? 1 : 0;
}
