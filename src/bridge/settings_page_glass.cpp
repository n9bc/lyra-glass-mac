// Lyra — native Settings entries for what only Lyra Glass offers: the
// Transverters page (XvtrSlots) and the S-Meter card's face (MeterModel).
// Lyra Mac Edition has neither, and nothing here runs in it.
//
// Nothing here keys the radio.  A transverter slot carries the locks that keep
// the radio's PA out of a transverter and hold a band receive-only, and they
// hold only while a slot covers the frequency, so a save that would take the
// slot away from under the radio's dial or transmit frequency is refused.

#include "bridge/settings_pages_internal.h"
#include "bridge/transverter_check.h"

#include "hl2_stream.h"
#include "meter_styles.h"
#include "metermodel.h"
#include "xvtrslots.h"

#include <QSettings>
#include <QVariantList>
#include <QVariantMap>

#include <array>
#include <initializer_list>
#include <string>
#include <vector>

namespace lyra::bridge::settings_pages {

namespace {

using lyra::ui::MeterModel;
using lyra::ui::XvtrSlots;

XvtrSlots *slotsOf(const Services &s) { return s.stream ? s.stream->xvtrSlots() : nullptr; }

QString setUpKey(int i) { return QStringLiteral("xvtr/%1/setUp").arg(i); }

// Which slots the operator has saved.  XvtrSlots starts with three examples
// (2m, 70cm, 23cm) already enabled, so "enabled" alone does not mean that
// there is a transverter.  Kept here: the console reads it with every state.
std::array<bool, XvtrSlots::kCount> &setUpFlags()
{
    static std::array<bool, XvtrSlots::kCount> flags = [] {
        std::array<bool, XvtrSlots::kCount> f{};
        const QSettings q;
        for (int i = 0; i < XvtrSlots::kCount; ++i) f[size_t(i)] = q.value(setUpKey(i), false).toBool();
        return f;
    }();
    return flags;
}

QVariantMap slotRow(const XvtrSlots &xv, int i)
{
    return {{QStringLiteral("index"), i},
            {QStringLiteral("enabled"), xv.slotEnabled(i)},
            {QStringLiteral("setUp"), setUpFlags()[size_t(i)]},
            {QStringLiteral("name"), xv.slotName(i)},
            {QStringLiteral("low"), xv.slotRfLoHz(i)},
            {QStringLiteral("high"), xv.slotRfHiHz(i)},
            {QStringLiteral("lo"), xv.slotLoHz(i)},
            {QStringLiteral("error"), xv.slotErrorHz(i)},
            {QStringLiteral("disablePa"), xv.slotDisablePa(i)},
            {QStringLiteral("rxOnly"), xv.slotRxOnly(i)}};
}

// Saves one slot.  Empty when it was saved, else why not.
QString saveSlot(const Services &s, const QVariantMap &a)
{
    XvtrSlots *xv = slotsOf(s);
    if (!xv) return QStringLiteral("The radio engine is not running yet.");
    // Every value is asked for: a lock left out must not read as "off".
    for (const char *key : {"index", "enabled", "name", "low", "high", "lo", "error", "disablePa", "rxOnly"})
        if (!a.contains(QLatin1String(key))) return QStringLiteral("Something is missing, so nothing was saved.");
    bool numbers = true;
    const auto number = [&](const char *key) {
        bool ok = false;
        const double v = a.value(QLatin1String(key)).toDouble(&ok);
        numbers = numbers && ok;
        return v;
    };
    const double at = number("index"), low = number("low"), high = number("high"), lo = number("lo"), error = number("error");
    if (!numbers) return QStringLiteral("One of the frequencies can't be used.");
    if (!(at >= 0 && at < XvtrSlots::kCount)) return QStringLiteral("There is no such slot.");
    const int i = int(at);
    const bool enabled = a.value(QStringLiteral("enabled")).toBool();
    const QString name = a.value(QStringLiteral("name")).toString().trimmed();
    // Not left to the page that sent it: an overlap could put a slot without
    // the locks over one that has them.
    std::vector<transverter::Slot> all;
    for (int o = 0; o < XvtrSlots::kCount; ++o)
        all.push_back({o, xv->slotEnabled(o), setUpFlags()[size_t(o)], xv->slotName(o).toStdString(),
                       xv->slotRfLoHz(o), xv->slotRfHiHz(o), xv->slotLoHz(o), xv->slotErrorHz(o)});
    const std::string wrong = transverter::problem({i, enabled, true, name.toStdString(), low, high, lo, error}, int(name.size()), all);
    if (!wrong.empty()) return QString::fromStdString(wrong);

    if (s.stream->moxActive() || s.stream->txDisplayActive())
        return QStringLiteral("Stop transmitting first.");
    // In use: the dial, RX2, VFO B or the transmit frequency is in this slot.
    for (const quint32 hz : {s.stream->rx1FreqHz(), s.stream->rx2FreqHz(), s.stream->vfoBHz(), s.stream->txFreqHz()}) {
        const bool stays = enabled && double(hz) >= low && double(hz) <= high;
        if (xv->matchingSlot(qint64(hz)) == i && !stays)
            return QStringLiteral("The radio is tuned to %1 MHz, in this transverter's band. Tune both VFOs to another band first.")
                .arg(hz / 1.0e6, 0, 'f', 3);
    }

    QSettings().setValue(setUpKey(i), true);
    setUpFlags()[size_t(i)] = true;
    xv->setSlot(i, enabled, name, low, high, lo, error,
                a.value(QStringLiteral("disablePa")).toBool(), a.value(QStringLiteral("rxOnly")).toBool());
    return {};
}

const QString kFollows = QStringLiteral("meter/cardFollows");

bool &cardFollows()
{
    static bool on = QSettings().value(kFollows, false).toBool();
    return on;
}

// The meter as its face shows it.  Invalid until a face has been picked.
// The marks are built anew for each call, so a meter tick does without them.
QVariant meterReading(const Services &s, bool marks)
{
    const MeterModel *m = s.meter;
    if (!m || !cardFollows()) return {};
    QVariantMap r{{QStringLiteral("style"), m->activeStyle()},
                  {QStringLiteral("source"), m->source()},
                  {QStringLiteral("level"), m->level()},
                  {QStringLiteral("peak"), m->peak()},
                  {QStringLiteral("maxPeak"), m->maxPeak()},
                  {QStringLiteral("maxPeakOn"), m->maxPeakEnabled()},
                  {QStringLiteral("danger"), m->normAtS9()},
                  {QStringLiteral("text"), m->text()},
                  {QStringLiteral("dbm"), m->dbmText()},
                  {QStringLiteral("second"), m->snrText()},
                  {QStringLiteral("third"), m->secondary2Text()}};
    if (marks) r.insert(QStringLiteral("marks"), m->tickMarks());
    if (lyra::ui::meterstyle::usesLadderRows(m->activeStyle()))
        r.insert(QStringLiteral("rows"), m->ladderRows());
    return r;
}

} // namespace

void registerGlassPages(Table &t)
{
    // All eight, for the Settings page.
    t.actions["xvtr.slots"] = [](const Services &s, const QVariant &) -> QVariant {
        const XvtrSlots *xv = slotsOf(s);
        if (!xv) return {};
        QVariantList rows;
        for (int i = 0; i < XvtrSlots::kCount; ++i) rows.append(slotRow(*xv, i));
        return rows;
    };
    t.actions["xvtr.set"] = [](const Services &s, const QVariant &arg) -> QVariant { return saveSlot(s, arg.toMap()); };
    // The ones with a button: set up here, and on.
    t.actions["xvtr.bands"] = [](const Services &s, const QVariant &) -> QVariant {
        const XvtrSlots *xv = slotsOf(s);
        if (!xv) return {};
        QVariantList rows;
        for (int i = 0; i < XvtrSlots::kCount; ++i)
            if (setUpFlags()[size_t(i)] && xv->slotEnabled(i)) rows.append(slotRow(*xv, i));
        return rows;
    };
    // Goes to where the slot was last tuned.  The engine refuses it while keyed or replaying.
    t.actions["xvtr.tune"] = [](const Services &s, const QVariant &arg) -> QVariant {
        XvtrSlots *xv = slotsOf(s);
        const QVariantMap a = arg.toMap();
        const int i = a.value(QStringLiteral("index"), -1).toInt();
        if (!xv || i < 0 || i >= XvtrSlots::kCount || !setUpFlags()[size_t(i)]) return {};
        if (a.value(QStringLiteral("sub")).toBool()) xv->tuneSub(i);
        else xv->tune(i);
        return true;
    };

    t.entries["meterCard.follows"] = {
        [](const Services &) -> QVariant { return cardFollows(); },
        [](const Services &, const QVariant &v) -> bool {
            if (!v.canConvert<bool>()) return false;
            cardFollows() = v.toBool();
            QSettings().setValue(kFollows, cardFollows());
            return true;
        }};
    t.actions["meterCard.reading"] = [](const Services &s, const QVariant &) -> QVariant { return meterReading(s, true); };
    t.actions["meterCard.levels"] = [](const Services &s, const QVariant &) -> QVariant { return meterReading(s, false); };
}

} // namespace lyra::bridge::settings_pages
