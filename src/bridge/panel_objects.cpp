// Lyra — panel objects.  See panel_objects.h.

#include "bridge/panel_objects.h"

#include <QHash>
#include <QMetaMethod>
#include <QMetaObject>
#include <QMetaProperty>
#include <QSet>

#include <array>

namespace lyra::bridge::panel_objects {

namespace {

// What a panel may change on one object.  `all` allows every writable
// property and every Q_INVOKABLE; otherwise only the named ones.
struct Policy {
    bool all = false;
    QSet<QByteArray> properties;
    QSet<QByteArray> methods;
};

const QHash<QString, Policy> &policies()
{
    static const QHash<QString, Policy> p = {
        // The TX rack's audio stages: they shape the mic audio and never key.
        {QStringLiteral("speech"), {true, {}, {}}},
        {QStringLiteral("combinator"), {true, {}, {}}},
        {QStringLiteral("plate"), {true, {}, {}}},
        // The manual-ATU memory: pick the antenna, store / edit / delete points.  Not the
        // dial (the stream drives it) nor the Settings-only antenna and match options.
        {QStringLiteral("tuner"),
         {false,
          {"activeAntenna", "collapsed"},
          {"storePoint", "updatePoint", "deletePoint", "antennaCoversFreq"}}},
        // The DSP engine: read for the receiver's mode; the CW decoder's own switches and
        // knobs, its signal metric and its callsign lookups.  Nothing that keys or tunes.
        {QStringLiteral("engine"),
         {false,
          {"cwDecodeEnabled", "cwDecodeEngine"},
          {"setCwDecodeBandwidthHz", "setCwDecodeSpeedWpm", "setCwDecodeTracking",
           "setCwDecodeMatchedFilter", "setCwDecodeSquelch", "setCwBlankPenalty",
           "cwDecodeMetric", "cwCallKnown", "cwNoteConfirmedCall"}}},
        // Prefs: the CW decoder's persisted knobs and display.
        {QStringLiteral("prefs"),
         {false,
          {"cwDecodeColor", "cwDecodeFontSize", "cwDecodeBandwidth", "cwDecodeSpeed",
           "cwDecodeEngine", "cwBlankPenalty", "cwDecodeTracking", "cwDecodeMatchedFilter",
           "cwDecodeSquelchOn", "cwDecodeSquelchValue"},
          {}}},
        // The spot bank, for "is this call spotted here" (read only).
        {QStringLiteral("spots"), {false, {}, {"isSpottedHere"}}},
        {QStringLiteral("cwmacros"),
         // The QSO card's grabs, and the CW console: the contact row, the macro and token
         // banks, and sending a macro. sendIndex keys through the stream's CW keyer, which
         // ignores it outside CW mode. The set methods and expand send nothing.
         {false, {"hisCall", "opName", "rst", "serial", "typeAhead"},
          {"expand", "sendIndex", "cwTaken", "stop", "bumpSerial", "setMacro", "addMacro", "removeMacro",
           "setToken", "addToken", "removeToken",
           "useSet", "addSet", "renameSet", "removeSet", "freeSetName"}}},
        // The QSO tracker: start a new QSO.  The decoded copy feeds it from the engine side
        // (-preparePanel:), not from a panel.
        {QStringLiteral("qso"), {false, {}, {"reset"}}},
        // The voice keyer's clip bank: the Voice Keyer panel's
        // rename / F-key / gain / delete, and the WAV import and folder the console's own
        // file pickers chose (clip management; nothing here keys).
        {QStringLiteral("clips"),
         {false, {}, {"setLabel", "setFkey", "setGainDb", "remove", "importWav", "setClipsDir"}}},
        // The voice keyer. playOta keys the radio through the keyer's own seam (gated by its
        // `live` opt-in and voice mode, as in the Qt panel); the panel itself opens only while
        // console TX is on.
        {QStringLiteral("voicekeyer"),
         {false,
          {"live", "gainDb", "bypassDsp"},
          {"playOta", "playReview", "stop", "startRecord", "stopRecord", "cancelCountdown",
           "openClipsFolder"}}},
        // The radio stream: the keyer speed (the decoder's "match TX speed", the CW
        // console's WPM) and the PureSignal bench controls.
        {QStringLiteral("stream"),
         {false,
          {"cwKeyerSpeedWpm",
           // The PureSignal and Amp View bench panels: arming, the plot hold and the
           // hardware peak.  None keys; their 2-tone test goes through TxController.
           "psArmed", "psAmpPlotHeld", "psHwPeak"},
          // The CW console's free-hand line: the software keyer (no-op outside CW mode).
          {"sendCw", "cwTypeAhead", "cwBackspaceTypeAhead",
           // PureSignal: restart calibration; Amp View: hold the live TX peak.
           "resetPureSignal", "capturePsGetPk"}}},
    };
    return p;
}

const Policy *policyFor(const QString &object)
{
    const auto it = policies().constFind(object);
    return it == policies().cend() ? nullptr : &*it;
}

QMetaProperty findProperty(QObject *o, const QByteArray &name)
{
    if (!o) return {};
    const int idx = o->metaObject()->indexOfProperty(name.constData());
    return idx < 0 ? QMetaProperty() : o->metaObject()->property(idx);
}

// The invokable `name` taking `argc` arguments.
QMetaMethod findMethod(QObject *o, const QByteArray &name, int argc)
{
    if (!o) return {};
    const QMetaObject *mo = o->metaObject();
    for (int i = QObject::staticMetaObject.methodCount(); i < mo->methodCount(); ++i) {
        const QMetaMethod m = mo->method(i);
        if (m.methodType() != QMetaMethod::Method && m.methodType() != QMetaMethod::Slot) continue;
        if (m.name() == name && m.parameterCount() == argc) return m;
    }
    return {};
}

} // namespace

bool known(const QString &object) { return policyFor(object) != nullptr; }

QVariant read(QObject *o, const QByteArray &property)
{
    const QMetaProperty p = findProperty(o, property);
    return p.isValid() ? p.read(o) : QVariant();
}

bool write(const QString &object, QObject *o, const QByteArray &property, const QVariant &value)
{
    const Policy *pol = policyFor(object);
    if (!pol || !(pol->all || pol->properties.contains(property))) return false;
    const QMetaProperty p = findProperty(o, property);
    if (!p.isValid() || !p.isWritable()) return false;
    QVariant v = value;
    if (!v.convert(p.metaType())) return false;
    return p.write(o, v);
}

QVariant invoke(const QString &object, QObject *o, const QByteArray &method,
                const QVariantList &args, bool *ok)
{
    if (ok) *ok = false;
    const Policy *pol = policyFor(object);
    if (!pol || !(pol->all || pol->methods.contains(method))) return {};
    constexpr int kMaxArgs = 10;   // QMetaMethod::invoke's limit
    if (args.size() > kMaxArgs) return {};
    const QMetaMethod m = findMethod(o, method, static_cast<int>(args.size()));
    if (!m.isValid()) return {};

    std::array<QVariant, kMaxArgs> converted;
    std::array<QGenericArgument, kMaxArgs> generic;
    for (int i = 0; i < args.size(); ++i) {
        converted[i] = args[i];
        if (!converted[i].convert(m.parameterMetaType(i))) return {};
        generic[i] = QGenericArgument(m.parameterMetaType(i).name(), converted[i].constData());
    }
    const QMetaType rt = m.returnMetaType();
    const bool returns = rt.isValid() && rt.id() != QMetaType::Void;
    QVariant result = returns ? QVariant(rt) : QVariant();
    const QGenericReturnArgument ret = returns
        ? QGenericReturnArgument(rt.name(), result.data()) : QGenericReturnArgument();
    const bool ran = m.invoke(o, Qt::DirectConnection, ret, generic[0], generic[1], generic[2],
                              generic[3], generic[4], generic[5], generic[6], generic[7],
                              generic[8], generic[9]);
    if (ok) *ok = ran;
    return ran ? result : QVariant();
}

PanelRelay::PanelRelay(QObject *source, std::function<void()> handler, QObject *parent)
    : QObject(parent), handler_(std::move(handler))
{
    if (!source) return;
    const QMetaMethod slot = metaObject()->method(metaObject()->indexOfSlot("relay()"));
    const QMetaObject *mo = source->metaObject();
    for (int i = QObject::staticMetaObject.methodCount(); i < mo->methodCount(); ++i) {
        const QMetaMethod m = mo->method(i);
        if (m.methodType() == QMetaMethod::Signal) QObject::connect(source, m, this, slot);
    }
}

void PanelRelay::relay()
{
    if (handler_) handler_();
}

} // namespace lyra::bridge::panel_objects
