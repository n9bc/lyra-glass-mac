// Lyra — #176 CW macro bank (named click/F-key send macros for the CW console).
//
// Single source of truth for the CW memory macros + the "current contact" row
// the tokens fill from.  Owns expand() + send() so BOTH triggers use ONE path:
//   - QML chip click  -> CwMacros.sendIndex(i)
//   - MainWindow F1-F12 key -> CwMacros.sendByFkey(n)   (global, like a real
//     keyer — QML Shortcut doesn't fire inside the QQuickWidget docks)
// Macros + serial persist to QSettings (cw/*); the contact call/name are
// session-live (a fresh QSO each session).  Text tokens: {MYCALL}
// (Prefs.callsign), {CALL}/{RST}/{NAME} (contact row), {#} (serial).  Action
// token: {LOG} — stripped from the keyed CW, fires logQsoRequested() so a
// linked SDRLogger+ (Combo) logs the QSO (e.g. "TU 73 {MYCALL} ee {LOG}").
// Sends via HL2Stream::sendCw.
//
// The macros can be kept in several named sets, one of them in use: that one is what
// macros(), sendIndex() and sendByFkey() work on.  The tokens, serial number and
// contact row are shared.  Storage: cw/macroSets has every set, written only once
// there has been more than the first; cw/macros always has a bank an older build can
// use, the set in use or, while that is blank, the one before it.  Macros that an older
// build adds there go back into that set; a bank changed in any other way, or restored
// from a backup older than the sets, becomes a set of its own unless there is an equal
// one (see loadSets()).

#pragma once

#include <QJsonArray>
#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVector>

class QSettings;
class QTimer;
namespace lyra { namespace ipc { class HL2Stream; } }

namespace lyra::ui {

class Prefs;

class CwMacroModel : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList macros READ macros NOTIFY macrosChanged)
    Q_PROPERTY(QVariantList tokens READ tokens NOTIFY tokensChanged)
    Q_PROPERTY(int    sendingIndex READ sendingIndex NOTIFY sendingChanged)
    Q_PROPERTY(QString hisCall READ hisCall WRITE setHisCall NOTIFY contactChanged)
    Q_PROPERTY(QString rst     READ rst     WRITE setRst     NOTIFY contactChanged)
    Q_PROPERTY(QString opName  READ opName  WRITE setOpName  NOTIFY contactChanged)
    Q_PROPERTY(int     serial  READ serial  WRITE setSerial  NOTIFY serialChanged)
    // #105 CW-3b — CW console send mode: false = Manual (compose then
    // Send/Enter), true = Auto (send as you type / CWX type-ahead).
    // Persisted (cw/typeAhead).
    Q_PROPERTY(bool    typeAhead READ typeAhead WRITE setTypeAhead NOTIFY typeAheadChanged)
    Q_PROPERTY(QVariantList macroSets READ macroSets NOTIFY setsChanged)
    Q_PROPERTY(int     setIndex READ setIndex NOTIFY setsChanged)
    // Stays with a set through a rename and as others come and go.
    Q_PROPERTY(QString setId    READ setId    NOTIFY setsChanged)
    // Why the set in use can't be changed now; "" when it can.  Read it when it is needed:
    // the keyer does not say when it is done.
    Q_PROPERTY(QString setRefusal READ setRefusal)
    // Why nothing that is saved can be changed now, macros, tokens, names, serial number and
    // typeAhead alike: a restored backup waits to be read.  "" when it can.
    Q_PROPERTY(QString editRefusal READ editRefusal)
    // Goes up when a restored backup is read: a macro's place then holds another one.
    Q_PROPERTY(int     loads    READ loads    NOTIFY setsChanged)
public:
    CwMacroModel(Prefs *prefs, lyra::ipc::HL2Stream *stream,
                 QObject *parent = nullptr);

    QVariantList macros() const;          // [{name,text,fkey,user}] for the QML Repeater
    QVariantList tokens() const;          // [{index,name,value}] personal tokens
    int  sendingIndex() const { return sendingIndex_; }
    QString hisCall() const { return hisCall_; }
    QString rst()     const { return rst_; }
    QString opName()  const { return opName_; }
    int     serial()  const { return serial_; }
    bool    typeAhead() const { return typeAhead_; }
    QVariantList macroSets() const;       // [{index,name}]
    int     setIndex() const { return set_; }
    QString setId() const { return sets_[set_].id; }
    QString setRefusal() const;
    QString editRefusal() const;
    int     loads() const { return loads_; }

    // A backup's "cw" section was just written to the settings: reads them again, or once
    // the CW that is going out has ended.  Until then every edit is refused, as it would be
    // saved over them.
    void reloadRestored();

    void setTypeAhead(bool on);
    void setHisCall(const QString &s);
    void setRst(const QString &s);
    void setOpName(const QString &s);
    void setSerial(int n);

    // Token substitution: {MYCALL} {CALL} {RST} {NAME} {#} (case-insensitive).
    Q_INVOKABLE QString expand(const QString &text) const;

    Q_INVOKABLE void sendIndex(int i);    // expand macros[i] -> keyer + sending state
    // Right after HL2Stream::sendCw(): whether it took the text.  False when it was dropped:
    // outside CW, refused by the key-down gate, or with CW stopped.
    Q_INVOKABLE bool cwTaken() const;
    Q_INVOKABLE void stop();              // abort keying + clear sending
    Q_INVOKABLE void bumpSerial(int delta);

    // Editing (persisted).  addMacro assigns the next free F-key; user=true.
    Q_INVOKABLE void setMacro(int i, const QString &name, const QString &text);
    Q_INVOKABLE void addMacro(const QString &name, const QString &text);
    Q_INVOKABLE void removeMacro(int i);

    // Personal tokens (name→value), persisted.  Expanded in macros + the
    // keyboard line after the built-ins (so the 5 built-in names win).
    Q_INVOKABLE void setToken(int i, const QString &name, const QString &value);
    Q_INVOKABLE void addToken(const QString &name, const QString &value);
    Q_INVOKABLE void removeToken(int i);

    // The sets of macros.  Each returns "" when done, else why not, in a sentence.  None
    // sends anything, and the set in use can't change while CW is going out.
    static constexpr int kMaxSetName = 24;
    Q_INVOKABLE QString useSet(int i);
    // `from`: "blank", "copy" (of the set in use), "everyday", "contest" or "cwt".  A ready-made
    // set's tokens that the operator does not have are added blank.  The new set is used.
    Q_INVOKABLE QString addSet(const QString &name, const QString &from);
    Q_INVOKABLE QString renameSet(int i, const QString &name);
    Q_INVOKABLE QString removeSet(int i);
    // `base`, or with a number when a set has that name.
    Q_INVOKABLE QString freeSetName(const QString &base) const;

    // MainWindow F-key hook (global accelerator).  fn = 1..12.
    void sendByFkey(int fn);

signals:
    void macrosChanged();
    void tokensChanged();
    void sendingChanged();
    void serialChanged();
    void typeAheadChanged();
    void contactChanged();
    void setsChanged();
    // Emitted when a sent macro contained the {LOG} action token — the CW
    // Console asking a linked SDRLogger+ (Combo) to log the current QSO. The
    // token itself is stripped from the keyed text (never sent as morse); this
    // fires alongside the send. Self-authorizing consent: the operator put
    // {LOG} in the macro on purpose. See combo_link_design.md Stage B.
    void logQsoRequested();

private:
    struct Macro { QString name; QString text; int fkey = 0; bool user = false; };
    struct Token { QString name; QString value; };
    struct MacroSet { QString id; QString name; QVector<Macro> macros; };
    void load(bool restored = false);
    void loadSets(QSettings &s, bool restored);
    bool sending() const;
    void save();
    void saveTokens() const;
    static QVector<Macro> readMacros(const QJsonArray &stored, bool *whole);
    static QJsonArray writeMacros(const QVector<Macro> &macros, const QString &setId);
    static QVector<Macro> readyMade(const QString &kind);
    int     indexOfSet(const QString &id) const;
    QString nameProblem(const QString &name, int except) const;
    void    showSet(int i);
    void seedDefaults();
    void startSending(int i, const QString &expanded);

    lyra::ui::Prefs      *prefs_  = nullptr;
    lyra::ipc::HL2Stream *stream_ = nullptr;
    QVector<Macro> macros_;          // of the set in use; save() puts them in sets_
    QVector<MacroSet> sets_;         // never empty once loaded
    int      set_ = 0;
    QString  bankSet_;               // the id of the set that cw/macros holds
    bool     setsStored_ = false;    // cw/macroSets is written
    QVector<Token> tokens_;
    int      sendingIndex_ = -1;
    QString  hisCall_;
    QString  rst_  = QStringLiteral("599");
    QString  opName_;
    int      serial_ = 1;
    bool     typeAhead_ = false;     // Manual by default (cw/typeAhead)
    QTimer  *sendTimer_ = nullptr;   // clears the sending highlight after the est. burst
    QTimer  *reloadTimer_ = nullptr; // runs while restored settings wait to be read
    int      loads_ = 0;
};

} // namespace lyra::ui
