// Lyra — forwards every Prefs property change to one callback, by name.
//
// The native Settings window (Observatory/Settings) binds Prefs properties by
// name, so it needs to hear about any of them changing without a hand-written
// connect per property.  SettingsRelay walks the Prefs meta-object once,
// connects each property's NOTIFY signal to its relay() slot, and in relay()
// maps the sending signal back to the property name.  Plain C++ (moc'd), so the
// Obj-C++ facade category can own one without moc touching the .mm.

#pragma once

#include <QByteArray>
#include <QHash>
#include <QList>
#include <QObject>

#include <functional>

namespace lyra::bridge {

class SettingsRelay : public QObject {
    Q_OBJECT
public:
    using Handler = std::function<void(const QByteArray &property)>;

    // Watches every notifying property of `source`; `handler` runs on the
    // thread `source` emits on (the main thread for Prefs).  `writableOnly`
    // skips read-only properties, for a model whose read-only ones are live
    // telemetry (MeterModel's level, peak, ...) that changes many times a second.
    SettingsRelay(QObject *source, Handler handler, QObject *parent = nullptr,
                  bool writableOnly = false);

private slots:
    void relay();

private:
    Handler handler_;
    // NOTIFY signal index -> the properties it reports (two properties may
    // share a signal).
    QHash<int, QList<QByteArray>> bySignal_;
};

} // namespace lyra::bridge
