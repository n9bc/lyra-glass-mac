// Lyra — #176 CW macro bank.  See CwMacroModel.h.

#include "CwMacroModel.h"

#include "prefs.h"
#include "hl2_stream.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QTimer>
#include <QUuid>
#include <algorithm>

namespace {
constexpr auto kMacrosKey    = "cw/macros";
constexpr auto kSetsKey      = "cw/macroSets";
constexpr auto kSerialKey    = "cw/serial";
constexpr auto kTokensKey    = "cw/tokens";
constexpr auto kTypeAheadKey = "cw/typeAhead";

QString newId() { return QUuid::createUuid().toString(QUuid::WithoutBraces); }

bool holdsSomething(const QVariant &v) {
    return v.isValid() && !(v.canConvert<QByteArray>() && v.toByteArray().isEmpty());
}

// Puts what could not be read whole beside the live settings, before they are written
// again.  Never over an earlier one.
void keepUnreadable(QSettings &s, const QString &name, const QVariant &found) {
    for (int n = 1;; ++n) {
        const QString key = QStringLiteral("cw/unreadable/%1-%2").arg(name).arg(n);
        if (!s.contains(key)) { s.setValue(key, found); return; }
        if (s.value(key) == found) return;
    }
}
}

namespace lyra::ui {

CwMacroModel::CwMacroModel(Prefs *prefs, lyra::ipc::HL2Stream *stream,
                           QObject *parent)
    : QObject(parent), prefs_(prefs), stream_(stream) {
    sendTimer_ = new QTimer(this);
    sendTimer_->setSingleShot(true);
    connect(sendTimer_, &QTimer::timeout, this, [this]() {
        sendingIndex_ = -1;
        emit sendingChanged();
    });
    reloadTimer_ = new QTimer(this);
    reloadTimer_->setInterval(100);
    connect(reloadTimer_, &QTimer::timeout, this, &CwMacroModel::reloadRestored);
    load();
}

void CwMacroModel::reloadRestored() {
    if (sending()) { reloadTimer_->start(); return; }
    reloadTimer_->stop();
    ++loads_;
    load(true);
    emit serialChanged();
    emit typeAheadChanged();
    emit tokensChanged();
    emit macrosChanged();
    emit setsChanged();
}

void CwMacroModel::seedDefaults() {
    macros_ = {
        {QStringLiteral("CQ"),         QStringLiteral("CQ CQ DE {MYCALL} {MYCALL} K"), 1, false},
        {QStringLiteral("CQ contest"), QStringLiteral("CQ TEST {MYCALL} {MYCALL}"),    2, false},
        {QStringLiteral("His call"),   QStringLiteral("{CALL}"),                       3, false},
        {QStringLiteral("Reply"),      QStringLiteral("{CALL} DE {MYCALL} {RST} {RST}"),4, false},
        {QStringLiteral("Exchange"),   QStringLiteral("{RST} {#} {#}"),                5, false},
        {QStringLiteral("TU 73"),      QStringLiteral("TU 73 {MYCALL} ee"),            6, false},
        {QStringLiteral("AGN?"),       QStringLiteral("AGN AGN"),                      7, false},
        {QStringLiteral("QRZ?"),       QStringLiteral("QRZ? DE {MYCALL}"),             8, false},
    };
}

void CwMacroModel::load(bool restored) {
    QSettings s;
    serial_    = std::max(1, s.value(kSerialKey, 1).toInt());
    typeAhead_ = s.value(kTypeAheadKey, false).toBool();
    loadSets(s, restored);

    tokens_.clear();
    const QByteArray traw = s.value(kTokensKey).toByteArray();
    if (!traw.isEmpty()) {
        const QJsonArray arr = QJsonDocument::fromJson(traw).array();
        for (const QJsonValue &v : arr) {
            const QJsonObject o = v.toObject();
            tokens_.push_back({o.value("name").toString(), o.value("value").toString()});
        }
    }
}

QVector<CwMacroModel::Macro> CwMacroModel::readMacros(const QJsonArray &stored, bool *whole) {
    QVector<Macro> out;
    for (const QJsonValue &v : stored) {
        if (!v.isObject()) { *whole = false; continue; }
        const QJsonObject o = v.toObject();
        out.push_back({o.value("name").toString(),
                       o.value("text").toString(),
                       o.value("fkey").toInt(0),
                       o.value("user").toBool(false)});
    }
    return out;
}

QJsonArray CwMacroModel::writeMacros(const QVector<Macro> &macros, const QString &setId) {
    QJsonArray arr;
    for (const Macro &m : macros) {
        QJsonObject o;
        o["name"] = m.name; o["text"] = m.text; o["fkey"] = m.fkey; o["user"] = m.user;
        if (!setId.isEmpty()) o["set"] = setId;
        arr.append(o);
    }
    return arr;
}

void CwMacroModel::loadSets(QSettings &s, bool restored) {
    // The bank.  Each macro this build puts there once there are sets names its set; an
    // older build writes the bank back without that.
    const QVariant bankFound = s.value(kMacrosKey);
    bool bankWhole = true;
    QVector<Macro> bank;
    QStringList bankSets;
    if (holdsSomething(bankFound)) {
        const QJsonDocument d = QJsonDocument::fromJson(bankFound.toByteArray());
        bankWhole = d.isArray();
        bank = readMacros(d.array(), &bankWhole);
        for (const QJsonValue &v : d.array()) bankSets << v.toObject().value("set").toString();
    }

    const QVariant setsFound = s.value(kSetsKey);
    bool setsWhole = true;
    sets_.clear();
    set_ = 0;
    bankSet_.clear();
    setsStored_ = false;
    if (holdsSomething(setsFound)) {
        setsStored_ = true;
        const QJsonObject o = QJsonDocument::fromJson(setsFound.toByteArray()).object();
        const QJsonArray stored = o.value("sets").toArray();
        setsWhole = !stored.isEmpty();
        for (const QJsonValue &v : stored) {
            const QJsonObject e = v.toObject();
            if (!e.value("macros").isArray()) { setsWhole = false; continue; }
            QString id = e.value("id").toString(), name = e.value("name").toString();
            if (id.isEmpty() || indexOfSet(id) >= 0) id = newId();
            if (name.simplified().isEmpty()) name = QStringLiteral("Set");
            sets_.push_back({id, freeSetName(name), readMacros(e.value("macros").toArray(), &setsWhole)});
        }
        set_ = std::max(0, indexOfSet(o.value("current").toString()));
        bankSet_ = o.value("bank").toString();
    }

    if (!bankWhole) keepUnreadable(s, QStringLiteral("macros"), bankFound);
    if (!setsWhole) keepUnreadable(s, QStringLiteral("macroSets"), setsFound);
    bool changed = !bankWhole || !setsWhole;
    // Not when the set it names could not be read: then the bank is all there is of that one.
    const bool ours = std::any_of(bankSets.cbegin(), bankSets.cend(), [this](const QString &id) { return indexOfSet(id) >= 0; });

    if (sets_.isEmpty()) {
        sets_.push_back({newId(), QStringLiteral("Set 1"), bank});
    } else if (bankWhole && !ours && !bank.isEmpty()) {
        // An older build changed the bank, a backup from before there were sets was restored,
        // or the bank's own set is lost.  Nothing stored tells the first two apart.  With every
        // macro of the set it was still in front, it is taken for that set with macros added: it
        // goes back there, and what it replaces is kept.  Any other is a new set, so that no set
        // gets macros that were never its own, and is used, as it is what the operator last had.
        // So is a set that a restored bank equals; without a restore, Lyra may have ended
        // between writing the sets and the bank, and the sets are right.
        const QJsonArray found = writeMacros(bank, {});
        const auto isFound = [&](const MacroSet &m) { return writeMacros(m.macros, {}) == found; };
        const auto same = std::find_if(sets_.cbegin(), sets_.cend(), isFound);
        if (same != sets_.cend()) {
            if (restored && !isFound(sets_[set_])) set_ = static_cast<int>(same - sets_.cbegin());
        } else {
            const int at = indexOfSet(bankSet_);
            const QVector<Macro> was = at < 0 ? QVector<Macro>() : sets_[at].macros;
            if (!was.isEmpty() && writeMacros(bank.mid(0, was.size()), {}) == writeMacros(was, {})) {
                sets_.push_back({newId(), freeSetName(sets_[at].name + QStringLiteral(" earlier")), was});
                sets_[at].macros = bank;
            } else {
                sets_.push_back({newId(), freeSetName(QStringLiteral("Restored")), bank});
                set_ = static_cast<int>(sets_.size()) - 1;
            }
        }
        changed = true;
    }

    macros_ = sets_[set_].macros;
    // First run, or the only bank was cleared.  A blank set among others stays blank.
    if (sets_.size() == 1 && macros_.isEmpty()) {
        seedDefaults();
        changed = true;
    }
    if (changed) save();
}

int CwMacroModel::indexOfSet(const QString &id) const {
    for (int i = 0; i < sets_.size(); ++i)
        if (sets_[i].id == id) return i;
    return -1;
}

QString CwMacroModel::nameProblem(const QString &name, int except) const {
    if (name.isEmpty()) return QStringLiteral("Give the set a name.");
    if (name.size() > kMaxSetName)
        return QStringLiteral("Use %1 characters or fewer.").arg(kMaxSetName);
    for (int i = 0; i < sets_.size(); ++i)
        if (i != except && sets_[i].name.compare(name, Qt::CaseInsensitive) == 0)
            return QStringLiteral("There is already a set called \u201C%1\u201D.").arg(sets_[i].name);
    return {};
}

QString CwMacroModel::freeSetName(const QString &base) const {
    QString name = base.simplified().left(kMaxSetName).trimmed();
    for (int n = 2; !nameProblem(name, -1).isEmpty() && !name.isEmpty(); ++n) {
        const QString number = QStringLiteral(" %1").arg(n);
        name = base.simplified().left(kMaxSetName - number.size()).trimmed() + number;
    }
    return name;
}

QVariantList CwMacroModel::macroSets() const {
    QVariantList out;
    for (int i = 0; i < sets_.size(); ++i)
        out.append(QVariantMap{{"index", i}, {"name", sets_[i].name}});
    return out;
}

bool CwMacroModel::sending() const {
    // The highlight's time is only an estimate, so the keyer is asked too.
    return sendingIndex_ != -1 || (stream_ && stream_->cwKeyerBusy());
}

QString CwMacroModel::setRefusal() const {
    return sending() ? QStringLiteral("Wait for the CW to end.") : editRefusal();
}

QString CwMacroModel::editRefusal() const {
    return reloadTimer_->isActive() ? QStringLiteral("Wait for the CW to end.") : QString();
}

void CwMacroModel::showSet(int i) {
    set_ = i;
    macros_ = sets_[i].macros;
    setsStored_ = true;
    save();
    emit macrosChanged();
    emit setsChanged();
}

QString CwMacroModel::useSet(int i) {
    if (i < 0 || i >= sets_.size()) return QStringLiteral("That set is no longer there.");
    if (i == set_) return {};
    if (const QString why = setRefusal(); !why.isEmpty()) return why;
    showSet(i);
    return {};
}

QString CwMacroModel::addSet(const QString &name, const QString &from) {
    const QString n = name.simplified();
    if (const QString why = nameProblem(n, -1); !why.isEmpty()) return why;
    if (const QString why = setRefusal(); !why.isEmpty()) return why;
    QVector<Macro> macros;
    if (from == QLatin1String("copy")) {
        macros = macros_;
    } else if (from != QLatin1String("blank")) {
        macros = readyMade(from);
        if (macros.isEmpty()) return QStringLiteral("There is no such ready-made set.");
        // A token nobody defined would be keyed as its letters; a blank one is left out.
        bool added = false;
        for (const char *token : {"ME", "QTH", "CWOPS"}) {
            const QString t = QLatin1String(token), used = QLatin1Char('{') + t + QLatin1Char('}');
            if (std::none_of(macros.cbegin(), macros.cend(), [&](const Macro &m) { return m.text.contains(used); })
                || std::any_of(tokens_.cbegin(), tokens_.cend(), [&](const Token &own) {
                       return own.name.compare(t, Qt::CaseInsensitive) == 0; }))
                continue;
            tokens_.push_back({t, QString()});
            added = true;
        }
        if (added) { saveTokens(); emit tokensChanged(); }
    }
    sets_.push_back({newId(), n, macros});
    showSet(static_cast<int>(sets_.size()) - 1);
    return {};
}

QString CwMacroModel::renameSet(int i, const QString &name) {
    if (i < 0 || i >= sets_.size()) return QStringLiteral("That set is no longer there.");
    const QString n = name.simplified();
    if (const QString why = nameProblem(n, i); !why.isEmpty()) return why;
    if (n == sets_[i].name) return {};
    if (const QString why = editRefusal(); !why.isEmpty()) return why;
    sets_[i].name = n;
    setsStored_ = true;
    save();
    emit setsChanged();
    return {};
}

QString CwMacroModel::removeSet(int i) {
    if (i < 0 || i >= sets_.size()) return QStringLiteral("That set is no longer there.");
    if (sets_.size() == 1) return QStringLiteral("The last set can\u2019t be deleted.");
    if (const QString why = i == set_ ? setRefusal() : editRefusal(); !why.isEmpty()) return why;
    sets_.remove(i);
    showSet(i < set_ ? set_ - 1 : std::min(set_, static_cast<int>(sets_.size()) - 1));
    return {};
}

QVector<CwMacroModel::Macro> CwMacroModel::readyMade(const QString &kind) {
    struct Row { const char *name, *text; };
    QVector<Row> rows;
    // {ME} is the operator's own name; {NAME} is the other station's, from the contact row.
    if (kind == QLatin1String("everyday"))
        rows = {{"CQ", "CQ CQ DE {MYCALL} {MYCALL} K"},
                {"Answer", "{CALL} DE {MYCALL} K"},
                {"Report", "{CALL} DE {MYCALL} = TNX FER CALL = UR {RST} {RST}"},
                {"Name QTH", "NAME {ME} {ME} = QTH {QTH} {QTH}"},
                {"73", "TNX FER QSO {NAME} 73 = {CALL} DE {MYCALL} |SK|"},
                {"Again", "AGN?"},
                {"QRZ?", "QRZ? DE {MYCALL}"},
                {"QRL?", "QRL?"}};
    // F1 to F6 of these two do what they do on the contest card.
    else if (kind == QLatin1String("contest"))
        rows = {{"CQ", "CQ TEST {MYCALL}"},
                {"Exchange", "{CALL} {RST} {#}"},
                {"TU", "TU {MYCALL}"},
                {"His call", "{CALL}"},
                {"Nr?", "NR?"},
                {"Again", "AGN"},
                {"My call", "{MYCALL}"},
                {"S&P exch", "TU {RST} {#}"}};
    else if (kind == QLatin1String("cwt"))   // {CWOPS}: a member's number, else a state or CWA
        rows = {{"CQ", "CQ CWT {MYCALL}"},
                {"Exchange", "{CALL} {ME} {CWOPS}"},
                {"TU", "TU {MYCALL}"},
                {"His call", "{CALL}"},
                {"Nr?", "NR?"},
                {"Again", "AGN"},
                {"My call", "{MYCALL}"},
                {"S&P exch", "TU {ME} {CWOPS}"}};
    QVector<Macro> out;
    for (const Row &r : rows)
        out.push_back({QString::fromLatin1(r.name), QString::fromLatin1(r.text),
                       static_cast<int>(out.size()) + 1, false});
    return out;
}

void CwMacroModel::saveTokens() const {
    QJsonArray arr;
    for (const Token &t : tokens_) {
        QJsonObject o;
        o["name"] = t.name; o["value"] = t.value;
        arr.append(o);
    }
    QSettings().setValue(kTokensKey, QJsonDocument(arr).toJson(QJsonDocument::Compact));
}

QVariantList CwMacroModel::tokens() const {
    QVariantList out;
    for (int i = 0; i < tokens_.size(); ++i) {
        QVariantMap e;
        e["index"] = i;
        e["name"]  = tokens_[i].name;
        e["value"] = tokens_[i].value;
        out.append(e);
    }
    return out;
}

void CwMacroModel::setToken(int i, const QString &name, const QString &value) {
    if (i < 0 || i >= tokens_.size() || !editRefusal().isEmpty()) return;
    tokens_[i].name = name;
    tokens_[i].value = value;
    saveTokens();
    emit tokensChanged();
    emit macrosChanged();   // previews re-expand
}

void CwMacroModel::addToken(const QString &name, const QString &value) {
    if (!editRefusal().isEmpty()) return;
    tokens_.push_back({name, value});
    saveTokens();
    emit tokensChanged();
    emit macrosChanged();
}

void CwMacroModel::removeToken(int i) {
    if (i < 0 || i >= tokens_.size() || !editRefusal().isEmpty()) return;
    tokens_.remove(i);
    saveTokens();
    emit tokensChanged();
    emit macrosChanged();
}

void CwMacroModel::save() {
    sets_[set_].macros = macros_;
    // An older build has only the bank, and fills a blank one with its own macros: it gets
    // the set in use, else the one it had, else any that has macros.
    int bank = set_;
    if (macros_.isEmpty()) {
        const int had = indexOfSet(bankSet_);
        if (had >= 0 && !sets_[had].macros.isEmpty()) bank = had;
        for (int i = 0; sets_[bank].macros.isEmpty() && i < sets_.size(); ++i)
            if (!sets_[i].macros.isEmpty()) bank = i;
    }
    bankSet_ = sets_[bank].id;
    QSettings s;
    // The sets first: should Lyra end between the two, load() goes by them.
    if (setsStored_) {
        QJsonArray sets;
        for (const MacroSet &m : sets_)
            sets.append(QJsonObject{{"id", m.id}, {"name", m.name}, {"macros", writeMacros(m.macros, {})}});
        s.setValue(kSetsKey, QJsonDocument(QJsonObject{{"current", sets_[set_].id}, {"bank", bankSet_}, {"sets", sets}})
                                 .toJson(QJsonDocument::Compact));
    }
    s.setValue(kMacrosKey, QJsonDocument(writeMacros(sets_[bank].macros, setsStored_ ? bankSet_ : QString()))
                               .toJson(QJsonDocument::Compact));
}

QVariantList CwMacroModel::macros() const {
    QVariantList out;
    for (int i = 0; i < macros_.size(); ++i) {
        const Macro &m = macros_[i];
        QVariantMap e;
        e["index"] = i;
        e["name"]  = m.name;
        e["text"]  = m.text;
        e["fkey"]  = m.fkey;
        e["user"]  = m.user;
        e["preview"] = expand(m.text);     // token-substituted, for the dim line
        out.append(e);
    }
    return out;
}

QString CwMacroModel::expand(const QString &text) const {
    QString s = text;
    const QString myCall = prefs_ ? prefs_->callsign().toUpper() : QString();
    s.replace(QStringLiteral("{MYCALL}"), myCall,            Qt::CaseInsensitive);
    s.replace(QStringLiteral("{CALL}"),   hisCall_.toUpper(),Qt::CaseInsensitive);
    s.replace(QStringLiteral("{RST}"),    rst_,              Qt::CaseInsensitive);
    s.replace(QStringLiteral("{NAME}"),   opName_,           Qt::CaseInsensitive);
    s.replace(QStringLiteral("{#}"),      QString::number(serial_), Qt::CaseInsensitive);
    // {LOG} is an ACTION token, not text — strip it so it's never keyed as
    // morse. The send path (sendIndex) detects it in the raw macro and emits
    // logQsoRequested() separately. Stripped here too so the macro preview
    // shows only what actually gets sent.
    s.replace(QStringLiteral("{LOG}"), QString(), Qt::CaseInsensitive);
    // Personal tokens last — the 5 built-in names above already won.
    for (const Token &t : tokens_) {
        if (t.name.isEmpty()) continue;
        s.replace(QLatin1Char('{') + t.name + QLatin1Char('}'), t.value, Qt::CaseInsensitive);
    }
    return s;
}

void CwMacroModel::startSending(int i, const QString &expanded) {
    sendingIndex_ = i;
    emit sendingChanged();
    // Estimate the keyed burst length so the highlight/progress clears itself:
    // ~PARIS, a char averages ~10 dot-units, unit = 1200/wpm ms.
    double wpm = stream_ ? stream_->cwKeyerSpeedWpm() : 25.0;
    if (wpm < 5.0) wpm = 25.0;
    const int ms = static_cast<int>(expanded.trimmed().length() * 10.0 * (1200.0 / wpm)) + 250;
    sendTimer_->start(ms);
}

bool CwMacroModel::cwTaken() const {
    using namespace lyra::engine::txrules;
    // sendCw's last checks come after the gate let the text by.  Text that it takes lifts a
    // stop, so one that is still there means that it took none.  Lifting it can bring out a
    // key that is still down: the gate refuses from there, and the keyer drops the text.
    // The gate, not keyRefusedText(), which can be about an earlier press.
    return stream_ && stream_->txModeIsCw()
        && stream_->keyDownRefusal(Source::CwKeyer) == Refusal::None
        && stream_->cwStopText().isEmpty();
}

void CwMacroModel::sendIndex(int i) {
    if (i < 0 || i >= macros_.size()) return;
    // Detect the {LOG} action token in the RAW macro (expand() strips it).
    const bool wantLog =
        macros_[i].text.contains(QStringLiteral("{LOG}"), Qt::CaseInsensitive);
    const QString expanded = expand(macros_[i].text);
    // A macro can be pure "{LOG}" (a log-only button) with no morse to send.  Any other
    // that comes out blank ("{CALL} {LOG}" with no call) sends nothing, so logs nothing.
    QString keyed = macros_[i].text;
    keyed.remove(QStringLiteral("{LOG}"), Qt::CaseInsensitive);
    if (!keyed.trimmed().isEmpty()) {
        if (expanded.trimmed().isEmpty()) return;
        // sendCw drops the text without a word outside CW, or when the key-down gate
        // refuses; then nothing lights up and no QSO is logged.  These are its own first two
        // checks, asked in the same turn of the main thread, where the mode and the gate's
        // locks are changed, so its answer is this one.  (cwKeyerBusy() can't tell: it stays
        // false until the keyer's thread wakes.)  It is called either way, as it is what
        // tells the operator of a refusal.  Its last checks show only afterwards: cwTaken().
        using namespace lyra::engine::txrules;
        const bool accepted = stream_ && stream_->txModeIsCw()
                              && stream_->keyDownRefusal(Source::CwKeyer) == Refusal::None;
        if (stream_) stream_->sendCw(expanded);
        if (!accepted || !cwTaken()) return;
        startSending(i, expanded);
    }
    if (wantLog) emit logQsoRequested();
}

void CwMacroModel::sendByFkey(int fn) {
    for (int i = 0; i < macros_.size(); ++i)
        if (macros_[i].fkey == fn) { sendIndex(i); return; }
}

void CwMacroModel::stop() {
    if (stream_) stream_->abortCw();
    sendTimer_->stop();
    if (sendingIndex_ != -1) { sendingIndex_ = -1; emit sendingChanged(); }
}

void CwMacroModel::bumpSerial(int delta) { setSerial(serial_ + delta); }

void CwMacroModel::setSerial(int n) {
    n = std::max(1, n);
    if (n == serial_ || !editRefusal().isEmpty()) return;
    serial_ = n;
    QSettings().setValue(kSerialKey, serial_);
    emit serialChanged();
    emit macrosChanged();   // {#} previews update
}

void CwMacroModel::setTypeAhead(bool on) {
    if (on == typeAhead_ || !editRefusal().isEmpty()) return;
    typeAhead_ = on;
    QSettings().setValue(kTypeAheadKey, typeAhead_);
    emit typeAheadChanged();
}

void CwMacroModel::setHisCall(const QString &s) {
    if (s == hisCall_) return; hisCall_ = s; emit contactChanged(); emit macrosChanged();
}
void CwMacroModel::setRst(const QString &s) {
    if (s == rst_) return; rst_ = s; emit contactChanged(); emit macrosChanged();
}
void CwMacroModel::setOpName(const QString &s) {
    if (s == opName_) return; opName_ = s; emit contactChanged(); emit macrosChanged();
}

void CwMacroModel::setMacro(int i, const QString &name, const QString &text) {
    if (i < 0 || i >= macros_.size() || !editRefusal().isEmpty()) return;
    macros_[i].name = name;
    macros_[i].text = text;
    save();
    emit macrosChanged();
}

void CwMacroModel::addMacro(const QString &name, const QString &text) {
    if (!editRefusal().isEmpty()) return;
    int nextF = 1;                       // assign the lowest free F-key (1..12)
    for (; nextF <= 12; ++nextF) {
        bool taken = false;
        for (const Macro &m : macros_) if (m.fkey == nextF) { taken = true; break; }
        if (!taken) break;
    }
    macros_.push_back({name.isEmpty() ? QStringLiteral("Macro") : name, text,
                       nextF <= 12 ? nextF : 0, true});
    save();
    emit macrosChanged();
}

void CwMacroModel::removeMacro(int i) {
    if (i < 0 || i >= macros_.size() || !editRefusal().isEmpty()) return;
    macros_.remove(i);
    save();
    emit macrosChanged();
}

} // namespace lyra::ui
