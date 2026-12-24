// Lyra — the engine objects the native tool panels (Observatory/Panels) address
// by name, and what each panel may change on them.
//
// A panel reads any Q_PROPERTY of its object and calls its Q_INVOKABLE
// methods, so most panels need no facade method of their own.  Writes and
// calls go through a per-object policy, because some objects transmit or arm
// transmit (a tune, a voice-keyer play, PureSignal's two-tone): those list
// exactly what a panel may touch, and keying itself only ever goes through
// TxController.  The audio-shaping models (speech, combinator, plate) change
// nothing but audio and allow every write and call.
//
// Plain C++ (PanelRelay is moc'd), main thread only.

#pragma once

#include <QByteArray>
#include <QObject>
#include <QString>
#include <QVariant>
#include <QVariantList>

#include <functional>

namespace lyra::bridge::panel_objects {

// True when `object` is a panel object name this file knows.
bool known(const QString &object);

// Invalid when the property does not exist.
QVariant read(QObject *o, const QByteArray &property);

// False when the property is unknown, read-only, not allowed for `object`, or
// the value does not convert.
bool write(const QString &object, QObject *o, const QByteArray &property, const QVariant &value);

// Calls the Q_INVOKABLE `method` with `args` (each converted to the parameter's
// type).  Returns its result (invalid for void), or invalid when the method is
// unknown, not allowed for `object`, or an argument does not convert.  *ok says
// whether the call ran.
QVariant invoke(const QString &object, QObject *o, const QByteArray &method,
                const QVariantList &args, bool *ok = nullptr);

// Reports every signal `source`'s own classes declare (not QObject's), so a
// panel hears property changes and the model's other signals (meters, lists)
// alike.  The handler runs on the source's thread (the main thread).
class PanelRelay : public QObject {
    Q_OBJECT
public:
    PanelRelay(QObject *source, std::function<void()> handler, QObject *parent = nullptr);

private slots:
    void relay();

private:
    std::function<void()> handler_;
};

} // namespace lyra::bridge::panel_objects
