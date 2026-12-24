// Lyra — EngineRxPort (see RxControlsPort.h).  Every call is guarded, so a
// missing object makes that call a no-op rather than a crash.

#include "engine/RxControlsPort.h"

#include "bandmemory.h"
#include "genslots.h"
#include "hl2_stream.h"
#include "prefs.h"
#include "wdsp_engine.h"

#include <QObject>
#include <QPointer>

namespace lyra::engine {
namespace {

class EngineRxPort final : public RxControls::Port {
public:
    EngineRxPort(QObject *ctx, lyra::ipc::HL2Stream *st, lyra::dsp::WdspEngine *we,
                 lyra::ui::Prefs *pr, lyra::ui::GenSlots *gen, lyra::ui::BandMemory *bm)
        : ctx_(ctx), st_(st), we_(we), pr_(pr), gen_(gen), bm_(bm) {}

    // Prefs
    void prefsSetSampleRate(int hz) override { if (pr_) pr_->setSampleRate(hz); }
    bool prefsZeroBeatMarkers() const override { return pr_ && pr_->zeroBeatMarkers(); }
    void watchZeroBeatMarkers(std::function<void()> fn) override
    {
        if (pr_ && ctx_)
            QObject::connect(pr_, &lyra::ui::Prefs::zeroBeatMarkersChanged, ctx_, std::move(fn));
    }
    int prefsCwDecodeBandwidth() const override { return pr_ ? pr_->cwDecodeBandwidth() : 0; }
    int prefsCwDecodeSpeed() const override { return pr_ ? pr_->cwDecodeSpeed() : 0; }
    bool prefsCwDecodeTracking() const override { return pr_ && pr_->cwDecodeTracking(); }
    bool prefsCwDecodeMatchedFilter() const override { return pr_ && pr_->cwDecodeMatchedFilter(); }
    bool prefsCwDecodeSquelchOn() const override { return pr_ && pr_->cwDecodeSquelchOn(); }
    double prefsCwDecodeSquelchValue() const override { return pr_ ? pr_->cwDecodeSquelchValue() : 0.0; }
    double prefsCwBlankPenalty() const override { return pr_ ? pr_->cwBlankPenalty() : 0.0; }
    int prefsCwDecodeEngine() const override { return pr_ ? pr_->cwDecodeEngine() : 0; }

    // Stream
    void streamSetSampleRate(int hz) override { if (st_) st_->setSampleRate(hz); }
    quint32 streamRx1FreqHz() const override { return st_ ? st_->rx1FreqHz() : 0; }
    quint32 streamRx2FreqHz() const override { return st_ ? st_->rx2FreqHz() : 0; }
    void streamSetRx1FreqHz(quint32 hz) override { if (st_) st_->setRx1FreqHz(hz); }
    void streamSetRx2FreqHz(quint32 hz) override { if (st_) st_->setRx2FreqHz(hz); }
    void streamSetSubEnabled(bool on) override { if (st_) st_->setSubEnabled(on); }

    // WDSP engine
    void engineSetSampleRate(int hz) override { if (we_) we_->setSampleRate(hz); }
    void engineSetZeroBeatEnabled(bool on) override { if (we_) we_->setZeroBeatEnabled(on); }
    void engineSetCwDecodeBandwidthHz(int hz) override { if (we_) we_->setCwDecodeBandwidthHz(hz); }
    void engineSetCwDecodeSpeedWpm(int wpm) override { if (we_) we_->setCwDecodeSpeedWpm(wpm); }
    void engineSetCwDecodeTracking(bool on) override { if (we_) we_->setCwDecodeTracking(on); }
    void engineSetCwDecodeMatchedFilter(bool on) override { if (we_) we_->setCwDecodeMatchedFilter(on); }
    void engineSetCwDecodeSquelch(bool on, double v) override { if (we_) we_->setCwDecodeSquelch(on, v); }
    void engineSetCwBlankPenalty(double p) override { if (we_) we_->setCwBlankPenalty(p); }
    void engineSetCwDecodeEngine(int e) override { if (we_) we_->setCwDecodeEngine(e); }

    // GEN slots and band memory
    void genDeactivate() override { if (gen_) gen_->deactivate(); }
    bool hasBandMemory() const override { return !bm_.isNull(); }
    int bandRecallFreq(const QString &band, int cur, int def, bool rx2) override
    {
        return bm_ ? bm_->recallFreq(band, cur, def, rx2) : def;
    }
    void bandApplyRx2Band(const QString &band) override { if (bm_) bm_->applyRx2Band(band); }

private:
    QPointer<QObject> ctx_;
    QPointer<lyra::ipc::HL2Stream> st_;
    QPointer<lyra::dsp::WdspEngine> we_;
    QPointer<lyra::ui::Prefs> pr_;
    QPointer<lyra::ui::GenSlots> gen_;
    QPointer<lyra::ui::BandMemory> bm_;
};

} // namespace

std::unique_ptr<RxControls::Port> makeEngineRxPort(QObject *context,
                                                   lyra::ipc::HL2Stream *stream,
                                                   lyra::dsp::WdspEngine *engine,
                                                   lyra::ui::Prefs *prefs,
                                                   lyra::ui::GenSlots *gen,
                                                   lyra::ui::BandMemory *bandMemory)
{
    return std::make_unique<EngineRxPort>(context, stream, engine, prefs, gen, bandMemory);
}

} // namespace lyra::engine
