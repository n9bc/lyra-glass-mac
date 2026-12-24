// Lyra — SettingsRelay.  See settings_relay.h.

#include "bridge/settings_relay.h"

#include <QMetaMethod>
#include <QMetaObject>
#include <QMetaProperty>

namespace lyra::bridge {

SettingsRelay::SettingsRelay(QObject *source, Handler handler, QObject *parent,
                             bool writableOnly)
    : QObject(parent), handler_(std::move(handler))
{
    if (!source) return;
    const QMetaObject *mo = source->metaObject();
    const int slot = metaObject()->indexOfSlot("relay()");
    const QMetaMethod relaySlot = metaObject()->method(slot);
    for (int i = mo->propertyOffset(); i < mo->propertyCount(); ++i) {
        const QMetaProperty p = mo->property(i);
        if (!p.hasNotifySignal() || (writableOnly && !p.isWritable())) continue;
        const int sig = p.notifySignalIndex();
        auto &names = bySignal_[sig];
        if (names.isEmpty())
            QObject::connect(source, p.notifySignal(), this, relaySlot);
        names.append(QByteArray(p.name()));
    }
}

void SettingsRelay::relay()
{
    if (!handler_) return;
    const auto it = bySignal_.constFind(senderSignalIndex());
    if (it == bySignal_.cend()) return;
    for (const QByteArray &name : *it)
        handler_(name);
}

} // namespace lyra::bridge
