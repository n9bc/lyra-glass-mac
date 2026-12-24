// Lyra — native Settings entries for the Filters / BCD page (SettingsDialog::
// buildFiltersBcdTab): the J16 open-collector table that drives an external
// filter board per band, its transmit-pin actions and PA gating, the HL2 IO
// board and the J3 Band Volts bit.  Same HL2Stream / OcControl calls as the
// classic tab; every grid edit goes through noteOcGridEdited() or
// applyOcEdit(), which persist oc/* and re-emit the current band's pattern.
//
// Nothing here keys the radio.  A wrong pin is a wrong filter on transmit, so
// the page asks before replacing the whole table, and pin edits made while
// transmitting wait for the next key-down unless "Allow hot switching" is on.
//
// Left out on the Mac: USB-BCD (the FTDI D2XX driver is Windows-only), the
// Protocol 2 radio-filter lamps (display only, for ANAN / Brick3), the inert
// split-pins box, and the IO board's transverter policy, which no longer
// changes what's sent (registers 0-4 always carry on-air RF).

#include "bridge/settings_pages_internal.h"

#include "bands.h"
#include "hl2_stream.h"
#include "oc/OcControl.h"
#include "xvtrslots.h"

#include <QVariantList>
#include <QVariantMap>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::ipc::HL2Stream;
using lyra::oc::OcAccessory;
using lyra::oc::OcControl;

const QString kHf = QStringLiteral("hf");
const QString kXvtr = QStringLiteral("xvtr");
const QString kSwl = QStringLiteral("swl");

OcControl *oc(const Services &s) { return s.stream ? s.stream->ocControl() : nullptr; }

QString xvtrName(const HL2Stream &st, int i)
{
    const lyra::ui::XvtrSlots *xv = st.xvtrSlots();
    QString name = xv ? xv->slotName(i).trimmed() : QString();
    return name.isEmpty() ? QStringLiteral("Xvtr %1").arg(i + 1) : name;
}

// The row the dial is on: {kind, index}, kind empty when no row applies
// (GEN, CB or outside the table).  Same precedence as the wire: an enabled
// transverter chip, then an amateur row, then a broadcast row.
QVariantMap liveRow(const HL2Stream &st)
{
    const quint32 rf = st.rx1FreqHz();
    const int xv = st.xvtrMatchingSlot(static_cast<qint64>(rf));
    if (xv >= 0) return {{QStringLiteral("kind"), kXvtr}, {QStringLiteral("index"), xv}};
    const int row = st.ocBandIndexForRf(rf);
    const int nHf = static_cast<int>(lyra::amateurBands().size());
    if (row >= 0 && row < nHf) return {{QStringLiteral("kind"), kHf}, {QStringLiteral("index"), row}};
    const int bc = OcControl::bcIndexOfRow(row);
    if (bc >= 0) return {{QStringLiteral("kind"), kSwl}, {QStringLiteral("index"), bc}};
    return {{QStringLiteral("kind"), QString()}, {QStringLiteral("index"), -1}};
}

QVariantMap gridRow(const QString &kind, int index, const QString &name, const QString &detail, quint8 rx,
                    quint8 tx, bool enabled)
{
    return {{QStringLiteral("kind"), kind},      {QStringLiteral("index"), index},
            {QStringLiteral("name"), name},      {QStringLiteral("detail"), detail},
            {QStringLiteral("rx"), int(rx)},     {QStringLiteral("tx"), int(tx)},
            {QStringLiteral("enabled"), enabled}};
}

// Sets or clears one J16 pin in one row's RX or TX mask.  The masks are read
// fresh here, so two quick clicks can't overwrite each other.
bool setPin(const Services &s, const QVariantMap &a)
{
    OcControl *o = oc(s);
    if (!o) return false;
    const QString kind = a.value(QStringLiteral("kind")).toString();
    const int index = a.value(QStringLiteral("index"), -1).toInt();
    const int pin = a.value(QStringLiteral("pin")).toInt();
    const bool tx = a.value(QStringLiteral("tx")).toBool();
    const bool on = a.value(QStringLiteral("on")).toBool();
    if (pin < 1 || pin > OcControl::kPins) return false;
    const quint8 bit = static_cast<quint8>(1u << (pin - 1));
    auto apply = [bit, on](quint8 m) { return static_cast<quint8>(on ? (m | bit) : (m & ~bit)); };
    if (kind == kXvtr) {
        if (index < 0 || index >= OcControl::kXvtrSlots) return false;
        if (tx) o->setTxMaskXvtr(index, apply(o->txMaskXvtr(index)));
        else o->setRxMaskXvtr(index, apply(o->rxMaskXvtr(index)));
    } else {
        int row = -1;
        if (kind == kHf && index >= 0 && index < static_cast<int>(lyra::amateurBands().size())) row = index;
        else if (kind == kSwl) row = o->bcRow(index);
        if (row < 0) return false;
        if (tx) o->setTxMaskA(row, apply(o->txMaskA(row)));
        else o->setRxMaskA(row, apply(o->rxMaskA(row)));
    }
    s.stream->noteOcGridEdited();   // N2ADR / Off become Custom; persist + re-emit
    return true;
}

void registerFilters(Table &t)
{
    t.entries["oc.accessory"] = {
        [](const Services &s) -> QVariant {
            return s.stream ? QVariant(static_cast<int>(s.stream->ocAccessory())) : QVariant();
        },
        [](const Services &s, const QVariant &v) -> bool {
            bool ok = false;
            const int m = v.toInt(&ok);
            if (!s.stream || !ok || m < 0 || m > 2) return false;
            s.stream->setOcAccessory(static_cast<OcAccessory>(m));
            return true;
        }};
    t.entries["oc.allowHotSwitch"] = {
        [](const Services &s) -> QVariant { return oc(s) ? QVariant(oc(s)->allowHotSwitch()) : QVariant(); },
        [](const Services &s, const QVariant &v) -> bool {
            if (!oc(s) || !v.canConvert<bool>()) return false;
            oc(s)->setAllowHotSwitch(v.toBool());
            s.stream->applyOcEdit();
            return true;
        }};

    // Every row of the table: amateur, transverter chips, then SWL broadcast.
    t.actions["oc.grid"] = [](const Services &s, const QVariant &) -> QVariant {
        const OcControl *o = oc(s);
        if (!o) return {};
        QVariantList rows;
        const auto &hf = lyra::amateurBands();
        for (int b = 0; b < static_cast<int>(hf.size()); ++b)
            rows.append(gridRow(kHf, b, QString::fromLatin1(hf[size_t(b)].name), QString(), o->rxMaskA(b),
                                o->txMaskA(b), true));
        const lyra::ui::XvtrSlots *xv = s.stream->xvtrSlots();
        for (int i = 0; i < OcControl::kXvtrSlots; ++i)
            rows.append(gridRow(kXvtr, i, xvtrName(*s.stream, i), QString(), o->rxMaskXvtr(i), o->txMaskXvtr(i),
                                xv && xv->slotEnabled(i)));
        const auto &bc = lyra::broadcastBands();
        for (int i = 0; i < static_cast<int>(bc.size()); ++i) {
            const int row = o->bcRow(i);
            if (row < 0) continue;
            const lyra::Band &b = bc[size_t(i)];
            rows.append(gridRow(kSwl, i, QStringLiteral("%1 BC").arg(QString::fromLatin1(b.name)),
                                QStringLiteral("%1–%2 MHz").arg(b.low / 1e6, 0, 'f', 3).arg(b.high / 1e6, 0, 'f', 3),
                                o->rxMaskA(row), o->txMaskA(row), true));
        }
        return rows;
    };
    // What the page polls: the pins on the wire now, and the row they come from.
    t.actions["oc.live"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return {};
        QVariantMap m = liveRow(*s.stream);
        m.insert(QStringLiteral("pins"), s.stream->ocBits());
        return m;
    };
    t.actions["oc.setPin"] = [](const Services &s, const QVariant &arg) -> QVariant {
        return setPin(s, arg.toMap()) ? QVariant(true) : QVariant();
    };
    // Replace the table: the stock N2ADR map (ham and SWL rows), or a Yaesu
    // A-D starting grid.  Transverter rows are kept.
    t.actions["oc.loadN2adr"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return {};
        s.stream->setOcAccessory(OcAccessory::N2adr);
        return true;
    };
    t.actions["oc.loadYaesuExample"] = [](const Services &s, const QVariant &) -> QVariant {
        if (!s.stream) return {};
        s.stream->stampOcYaesuExample();
        return true;
    };
    t.actions["oc.clearAll"] = [](const Services &s, const QVariant &) -> QVariant {
        OcControl *o = oc(s);
        if (!o) return {};
        for (int r = 0; r < o->nRows(); ++r) {
            o->setRxMaskA(r, 0);
            o->setTxMaskA(r, 0);
        }
        for (int i = 0; i < OcControl::kXvtrSlots; ++i) {
            o->setRxMaskXvtr(i, 0);
            o->setTxMaskXvtr(i, 0);
        }
        s.stream->setOcAccessory(OcAccessory::Custom);
        s.stream->applyOcEdit();
        return true;
    };

    // Transmit-pin actions and external-PA gating, for the HF group (group 0),
    // as the classic tab edits them.
    t.actions["oc.pins"] = [](const Services &s, const QVariant &) -> QVariant {
        const OcControl *o = oc(s);
        if (!o) return {};
        QVariantList out;
        for (int p = 0; p < OcControl::kPins; ++p)
            out.append(QVariantMap{{QStringLiteral("action"), static_cast<int>(o->txPinAction(0, p))},
                                   {QStringLiteral("paRx"), o->rxPinPa(0, p)},
                                   {QStringLiteral("paTx"), o->txPinPa(0, p)}});
        return out;
    };
    t.actions["oc.setPinAction"] = [](const Services &s, const QVariant &arg) -> QVariant {
        OcControl *o = oc(s);
        const QVariantMap a = arg.toMap();
        const int pin = a.value(QStringLiteral("pin")).toInt();
        const int action = a.value(QStringLiteral("action"), -1).toInt();
        if (!o || pin < 1 || pin > OcControl::kPins || action < 0 || action > 6) return {};
        o->setTxPinAction(0, pin, static_cast<lyra::oc::TxPinAction>(action));
        s.stream->applyOcEdit();
        return true;
    };
    t.actions["oc.setPinPa"] = [](const Services &s, const QVariant &arg) -> QVariant {
        OcControl *o = oc(s);
        const QVariantMap a = arg.toMap();
        const int pin = a.value(QStringLiteral("pin")).toInt();
        if (!o || pin < 1 || pin > OcControl::kPins) return {};
        const bool on = a.value(QStringLiteral("on")).toBool();
        if (a.value(QStringLiteral("tx")).toBool()) o->setTxPinPa(0, pin, on);
        else o->setRxPinPa(0, pin, on);
        s.stream->applyOcEdit();
        return true;
    };

    // The HL2 IO board (Protocol 1, I2C 0x1D) and the J3 Band Volts bit.
    t.entries["io.status"] = {[](const Services &s) -> QVariant {
        if (!s.stream) return {};
        switch (s.stream->ioboardStatus()) {
        case HL2Stream::IoboardStatus::Detected: return QStringLiteral("detected");
        case HL2Stream::IoboardStatus::ForcedPresent: return QStringLiteral("forced");
        case HL2Stream::IoboardStatus::Protocol2: return QStringLiteral("protocol2");
        case HL2Stream::IoboardStatus::NotDetected: break;
        }
        return QStringLiteral("none");
    }, nullptr};
    bind(t, "io.sendRxCodes", &Services::stream, &HL2Stream::ioboardSendRxFcodes, &HL2Stream::setIoboardSendRxFcodes);
    bind(t, "io.forcePresent", &Services::stream, &HL2Stream::ioboardForcePresent,
         &HL2Stream::setIoboardForcePresent);
    bind(t, "io.bandVolts", &Services::stream, &HL2Stream::bandVoltsOutput, &HL2Stream::setBandVoltsOutput);
}

} // namespace

void registerFiltersPage(Table &t)
{
    registerFilters(t);
}

} // namespace lyra::bridge::settings_pages
