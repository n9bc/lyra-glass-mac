// LyraDSP tests: the chain driver.  See chain_driver.h for the rules.
//
// Line cites: src/wdsp_engine.{h,cpp} at bfdd929; WDSP 2.11 files in
// "build/wdsp-macos/OpenHPSDR-wdsp/wdsp 2.11/Source".
#include "chain_driver.h"

#include "fp_env.h"

#include "wdsp.h"

#include <fftw3.h>

#include <algorithm>
#include <bit>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <iterator>
#include <sstream>
#include <system_error>
#include <thread>

namespace lyradsp_test {

namespace {

// Lyra's RX channel (src/wdsp_engine.h:94-107, opened at
// src/wdsp_engine.cpp:1319-1325).
constexpr int kRxInSize = 1024;
constexpr int kRxDspSize = 4096;
constexpr int kRxDspRate = 48000;
constexpr int kRxOutRate = 48000;
constexpr double kRxTDelayUp = 0.010;
constexpr double kRxTSlewUp = 0.025;
constexpr double kRxTDelayDown = 0.0;
constexpr double kRxTSlewDown = 0.010;
constexpr int kRxBlock = 1;

constexpr int kNnrSlots = 4;   // NNET_NSLOTS, nnet.h:41

// The output guard's size, in multiples of in_size.  channel.c:49-52 gives
// out_size = in_size / (in_rate / out_rate) when in_rate >= out_rate, so at most
// in_size, and in_size * (out_rate / in_rate) otherwise.  The driver opens RX
// at out_rate 48 kHz over in_rate >= 48 kHz (a ratio of at most 1); 4 also
// covers a 192 kHz output over a 48 kHz input, the widest out/in ratio among
// the 48 kHz x 2^k rates WDSP channels run at here.  A tracked geometry
// outside that ratio is refused, since the guard could not cover it.
constexpr int kMaxOutPerIn = 4;

void checkRateRatio(const ChannelGeometry &g)
{
    if (g.inRate <= 0 || g.outRate <= 0 ||
        static_cast<long long>(g.outRate) > static_cast<long long>(kMaxOutPerIn) * g.inRate)
        throw DriverError("rates in " + std::to_string(g.inRate) + " / out " +
                          std::to_string(g.outRate) + " exceed the output guard (out/in <= " +
                          std::to_string(kMaxOutPerIn) + ")");
}

// FFTW's wisdom lines when setUpProcess finished, sorted and unique.
std::vector<std::string> g_wisdomAtSetUp;

std::vector<std::string> currentWisdomLines()
{
    std::vector<std::string> lines;
    char *text = fftw_export_wisdom_to_string();
    if (!text) return lines;
    std::istringstream in(text);
    std::free(text);   // fftw_export_wisdom_to_string allocates with malloc
    std::string line;
    while (std::getline(in, line)) lines.push_back(line);
    std::sort(lines.begin(), lines.end());
    lines.erase(std::unique(lines.begin(), lines.end()), lines.end());
    return lines;
}

std::string joinNames(const std::vector<std::string> &names)
{
    std::string s;
    for (const std::string &n : names) {
        if (!s.empty()) s += ", ";
        s += n;
    }
    return s;
}

// Stops and closes a channel the driver opened, also on a DriverError.
class OpenRxChannel {
public:
    explicit OpenRxChannel(int channel) : channel_(channel) {}
    ~OpenRxChannel()
    {
        // dmode 1 waits for the downslew, which only fexchange0 can run, so on
        // this (the feeding) thread it times out after 100 ms
        // (channel.c:273-286).  Nothing is recorded after it.
        SetChannelState(channel_, 0, 1);
        CloseChannel(channel_);
    }
    OpenRxChannel(const OpenRxChannel &) = delete;
    OpenRxChannel &operator=(const OpenRxChannel &) = delete;

private:
    int channel_;
};

}  // namespace

int ChannelGeometry::dspInsize() const
{
    // channel.c:39-42
    return inRate >= dspRate ? dspSize * (inRate / dspRate)
                             : dspSize / (dspRate / inRate);
}

int ChannelGeometry::outSize() const
{
    // channel.c:49-52
    return inRate >= outRate ? inSize / (inRate / outRate)
                             : inSize * (outRate / inRate);
}

int ChannelGeometry::callsPerBlock() const
{
    const int insize = dspInsize();
    if (inSize <= 0 || insize <= 0 || insize % inSize != 0)
        throw DriverError("a DSP block of " + std::to_string(insize) +
                          " input samples is not a whole number of " +
                          std::to_string(inSize) + "-sample calls");
    return insize / inSize;
}

void applyLyraRxDefaults(int channel, int inRate, bool pushMode)
{
    // A bare ":N" cite is src/wdsp_engine.cpp line N at bfdd929; the second
    // cite on each setter is its WDSP 2.11 definition.  Each value is the one
    // the engine pushes when no preference has been saved.
    //
    // applyDspFilterTypes (src/wdsp_engine.cpp:1334, body :2713-2734).  USB is
    // the Phone family (:2667); its RX min-phase flag defaults false
    // (src/wdsp_engine.h:1513-1514, loaded with default false at
    // src/wdsp_engine.cpp:2685-2687).  TXASetMP is skipped: no TXA channel
    // exists (:2732).
    RXASetMP(channel, 0);                                // :2720; RXA.c:1113

    // Binaural off: panel copies I to Q, mono on both outputs.
    SetRXAPanelBinaural(channel, 0);                     // :1339; patchpanel.c:197

    // applyModeFilter (:1346, body :2640-2658).
    if (pushMode) {
        // mode_ "USB" (src/wdsp_engine.h:1534) -> 1 (modeToWdsp,
        // src/wdsp_engine.cpp:299).
        SetRXAMode(channel, 1);                          // :2647; RXA.c:873
        // SetRXANNRModel is skipped: NNR is off (:2651; nnrEnabled_ default
        // false, :783).  USB passband lo = filterLow_, hi = bw_ (:2588-2589):
        // filterLow_ 100.0 (src/wdsp_engine.h:1543), bw_ 2400
        // (src/wdsp_engine.h:1535).
        RXASetPassband(channel, 100.0, 2400.0);          // :2656; RXA.c:1092
    }

    // pushAgcMode (:1349, body :3959-3987): agcMode_ "med" (:791-792) ->
    // kAgcModeMed 3 (:168, :3968); MED keeps decay 250, hang 0, hang
    // threshold 100 (:3974).
    SetRXAAGCMode(channel, 3);                           // :3970; wcpAGC.c:375
    SetRXAAGCFixed(channel, 20.0);                       // :3972, kAgcFixedGainDb :216; wcpAGC.c:549
    SetRXAAGCDecay(channel, 250);                        // :3977; wcpAGC.c:427
    SetRXAAGCHang(channel, 0);                           // :3978; wcpAGC.c:436
    SetRXAAGCHangThreshold(channel, 100);                // :3979; wcpAGC.c:482

    // pushAgcThresh (:1356, body :4086-4112).
    SetRXAAGCSlope(channel, 35);                         // :4092, kAgcSlope :180; wcpAGC.c:540
    // agcThreshDb_ default -100.0 (:793-795, kAgcThreshDbFs :181); size
    // kAgcThreshFftSize 4096.0 (:182); rate = the channel's input rate.
    SetRXAAGCThresh(channel, -100.0, 4096.0,
                    static_cast<double>(inRate));        // :4094-4095; wcpAGC.c:508

    // AF gain: afGainDb_ default 0.0 dB (:718-720) as linear gain.
    SetRXAPanelGain1(channel, std::pow(10.0, 0.0 / 20.0));   // :1360-1361; patchpanel.c:152

    // pushNrState (:1365, body :3912-3952): nrMode_ 3 (:778-779), npeMethod_
    // 0 (:781-782), aepfEnabled_ true (:780), nrEnabled_ false (:777),
    // nnrEnabled_ false (:783), so emnrOn and nnrOn are false (:3917-3918).
    SetRXAEMNRgainMethod(channel, std::clamp(3, 1, 4) - 1);  // :3921; emnr.c:1327
    SetRXAEMNRnpeMethod(channel, 0);                     // :3923; emnr.c:1335
    SetRXAEMNRaeRun(channel, 1);                         // :3925; emnr.c:1343
    SetRXAEMNRpost2Run(channel, 1);                      // :3927; emnr.c:980 (runRxCase turns it off after)
    SetRXAEMNRPosition(channel, 1);                      // :3929; emnr.c:1351
    SetRXAEMNRRun(channel, 0);                           // :3930; emnr.c:1311
    // SetRXANNRModel and SetRXANNRMaskFloor are skipped while NNR is off (:3932).
    SetRXANNRRun(channel, 0);                            // :3939; nnr.c:770

    // pushAnfState (:1366, body :4275-4289): anfEnabled_ false (:799).
    SetRXAANFVals(channel, 64, 16, 1.0e-3, 1.0e-7);      // :4282; anf.c:185
    SetRXAANFRun(channel, 0);                            // :4283; anf.c:167

    // pushLmsState (:1367, body :4291-4309): lmsStrength_ 0.5 (:801-802),
    // lmsEnabled_ false (:800).  Taps and gain as :4298-4300 derive them.
    {
        const double s = std::clamp(0.5, 0.0, 1.0);
        const int taps = 32 + static_cast<int>(std::lround(96.0 * s));
        const double gain = 8.0e-5 + (16.0e-4 - 8.0e-5) * s;
        SetRXAANRVals(channel, taps, 16, gain, 1.0e-7);  // :4301; anr.c:184
    }
    SetRXAANRRun(channel, 0);                            // :4303; anr.c:167

    // pushNotches (:1368, body :4369-4389): no WDSP notches to delete
    // (wdspNotchCount_ 0, src/wdsp_engine.h:1586) and none saved to add
    // (:820-828); notchEnabled_ false (:819).
    RXANBPSetNotchesRun(channel, 0);                     // :4387-4388; nbp.c:499

    // pushSquelchState (:1369, body :4471-4505): squelchEnabled_ false
    // (:804), squelchThreshold_ 0.20 (:805-806); USB routes to SSQL.
    {
        const double t = std::clamp(0.20, 0.0, 1.0);
        SetRXASSQLTauMute(channel, 0.7);                 // :4485; ssql.c:349
        SetRXASSQLTauUnMute(channel, 0.1);               // :4486; ssql.c:361
        SetRXASSQLThreshold(channel, t * 0.65);          // :4487; ssql.c:339
        SetRXASSQLRun(channel, 0);                       // :4488; ssql.c:331
        SetRXAFMSQThreshold(channel, std::pow(10.0, -2.0 * t));  // :4492; fmsq.c:247
        SetRXAFMSQRun(channel, 0);                       // :4493; fmsq.c:239
        SetRXAAMSQMaxTail(channel, 0.5);                 // :4496; amsq.c:229
        SetRXAAMSQThreshold(channel, -160.0 + t * 130.0);    // :4498; amsq.c:219
        SetRXAAMSQRun(channel, 0);                       // :4499; amsq.c:211
    }

    // Noise blanker: skipped, with no effect on rxa[channel].  Lyra creates the
    // external blanker first (create_nobEXT, :1375-1381, nbCreated_ = true at
    // :1380), so pushNbState (:1382, body :4530-4547) pushes
    // SetEXTNOBThreshold(0, 7.25) (th = 12 - 9.5 * 0.5, :4535-4536, nbStrength_
    // 0.5 at :809-811) and SetEXTNOBRun(0, 0) (:4540-4543, nbEnabled_ false at
    // :807-808) to that blanker.  It sits outside the channel, and feedIq runs
    // xnobEXT only while nbEnabled_ is set (:6272-6274).  The driver skips the
    // blanker, so it skips these two setters too.

    // pushApfState (:1383, body :4582-4603): cwPitchHz_ 600 (:771-772),
    // apfGainDb_ 12.0 (:813-814), apfEnabled_ false (:812); USB is not CW.
    SetRXABiQuadFreq(channel, 600.0);                    // :4590; iir.c:331
    SetRXABiQuadBandwidth(channel, 75.0);                // :4591; iir.c:341
    SetRXABiQuadGain(channel, std::pow(10.0, 12.0 / 20.0));  // :4592-4593; iir.c:351
    SetRXABiQuadRun(channel, 0);                         // :4594; iir.c:322
}

CaseOutput runRxCase(const RxCaseSpec &spec)
{
    if (!spec.fill) throw DriverError("the case gives no input");
    const std::vector<std::string> overrides = overrideFilesInCwd();
    if (!overrides.empty())
        throw DriverError("the working directory holds " + joinNames(overrides));

    ChannelGeometry g{kRxInSize, kRxDspSize, spec.inRate, kRxDspRate, kRxOutRate};
    (void)g.callsPerBlock();   // reject an unblockable geometry before opening

    setCallerFz(false);
    OpenChannel(kRxChannel, g.inSize, g.dspSize, g.inRate, g.dspRate, g.outRate,
                0, 0, kRxTDelayUp, kRxTSlewUp, kRxTDelayDown, kRxTSlewDown, kRxBlock);
    OpenRxChannel open(kRxChannel);
    applyLyraRxDefaults(kRxChannel, g.inRate);
    SetRXAEMNRpost2Run(kRxChannel, 0);
    if (spec.setters) spec.setters(kRxChannel);
    SetChannelState(kRxChannel, 1, 0);   // as openRx1 ends (src/wdsp_engine.cpp:1523)

    int outSize = g.outSize();
    const int capacity = spec.maxOutComplex > 0 ? spec.maxOutComplex : outSize;
    if (outSize > capacity)
        throw DriverError("out_size " + std::to_string(outSize) +
                          " exceeds the output buffer of " + std::to_string(capacity));
    // The output buffer: the case's capacity, then a guard region of
    // kMaxOutPerIn * in_size complex samples.  fexchange0 copies exactly
    // a->out_size complex samples (iobuffs.c:506), and channel.c:49-52 derives
    // out_size <= in_size * max(1, out_rate / in_rate), so any out_size a
    // mis-tracked geometry yields for this in_size within that ratio lands
    // inside the buffer rather than past it.  Everything past the tracked
    // out_size is zeroed before each call and must still be zero after it.
    std::vector<double> in;
    std::vector<double> out;
    auto sizeOutput = [&]() {
        checkRateRatio(g);
        const std::size_t complexSamples = static_cast<std::size_t>(capacity) +
            static_cast<std::size_t>(kMaxOutPerIn) * static_cast<std::size_t>(g.inSize);
        if (out.size() < 2 * complexSamples) out.resize(2 * complexSamples);
    };
    sizeOutput();

    CaseOutput rec;
    int call = 0;
    for (int block = 0; block < spec.dspBlocks; ++block) {
        bool evented = false;
        for (const BlockEvent &e : spec.events) {
            if (e.block != block) continue;
            if (block < 1) throw DriverError("an event before block 1");
            if (!evented) {
                std::this_thread::sleep_for(std::chrono::milliseconds(kEventSettleMs));
                evented = true;
            }
            e.apply(kRxChannel, g);
        }
        if (evented) {
            outSize = g.outSize();
            if (outSize > capacity)
                throw DriverError("out_size " + std::to_string(outSize) +
                                  " exceeds the output buffer of " + std::to_string(capacity));
            sizeOutput();
        }
        if (block >= 2)
            std::this_thread::sleep_for(std::chrono::milliseconds(kBlockPaceMs));

        const int calls = g.callsPerBlock();
        in.assign(2 * static_cast<std::size_t>(g.inSize), 0.0);
        for (int k = 0; k < calls; ++k, ++call) {
            spec.fill(in.data(), g.inSize);
            std::fill(out.begin(), out.end(), 0.0);
            int error = 0;
            fexchange0(kRxChannel, in.data(), out.data(), &error);

            const std::size_t written = 2 * static_cast<std::size_t>(outSize);
            // A nonzero sample past the tracked out_size means the tracking is
            // wrong.  (A write of exact zeros there cannot be told apart from
            // no write; the first nonzero one raises.)
            for (std::size_t i = written; i < out.size(); ++i) {
                if (std::bit_cast<uint64_t>(out[i]) != 0)
                    throw DriverError("call " + std::to_string(call) +
                                      " wrote past the tracked out_size " +
                                      std::to_string(outSize));
            }
            rec.errors.push_back(error);
            rec.outComplex.push_back(static_cast<uint32_t>(outSize));
            rec.out.insert(rec.out.end(), out.begin(),
                           out.begin() + static_cast<std::ptrdiff_t>(written));
        }
    }
    return rec;   // `open` stops and closes the channel
}

std::vector<std::string> overrideFilesInCwd()
{
    static const char *const kNames[] = {
        "wdsp_nnr_0.bin", "wdsp_nnr_1.bin", "wdsp_nnr_2.bin", "wdsp_nnr_3.bin",
        "calculus", "zetaHat.bin",
    };
    std::vector<std::string> present;
    for (const char *name : kNames) {
        std::error_code ec;
        if (std::filesystem::exists(std::filesystem::path(name), ec) || ec)
            present.emplace_back(name);
    }
    return present;
}

void clearNnrModelPaths()
{
    for (int i = 0; i < kNnrSlots; ++i) SetNNRModelPathSlot(i, "");
}

std::string wisdomDirArg(const std::filesystem::path &dir)
{
    std::string s = dir.string();
    if (s.empty()) return s;
    while (s.size() > 1 && s.back() == '/') s.pop_back();
    if (s.back() != '/') s.push_back('/');
    return s;
}

bool setUpProcess(const std::filesystem::path &wisdomDir, std::string *err)
{
    const std::vector<std::string> overrides = overrideFilesInCwd();
    if (!overrides.empty()) {
        *err = "the working directory " + std::filesystem::current_path().string() +
               " holds " + joinNames(overrides) +
               ", which WDSP would read in place of its built-in data; "
               "run from a directory without them";
        return false;
    }

    clearNnrModelPaths();

    std::string dirArg = wisdomDirArg(wisdomDir);
    if (dirArg.empty()) {
        *err = "no wisdom directory given";
        return false;
    }
    const std::string file = dirArg + "wdspWisdom01";
    std::error_code ec;
    if (!std::filesystem::is_regular_file(file, ec)) {
        *err = file + " does not exist; build it with "
               "lyradsp_ref_runner --make-wisdom " + dirArg;
        return false;
    }
    if (fftw_import_wisdom_from_filename(file.c_str()) != 1) {
        *err = file + " does not import into " + fftw_version +
               "; rebuild it with lyradsp_ref_runner --make-wisdom " + dirArg;
        return false;
    }
    // The file imports, so WDSPwisdom imports it again and never rebuilds or
    // rewrites it (wisdom.c:52, :104).
    const int rc = WDSPwisdom(dirArg.data());
    if (rc != 0) {
        *err = "WDSPwisdom(\"" + dirArg + "\") returned " + std::to_string(rc) +
               ", expected 0";
        return false;
    }

    g_wisdomAtSetUp = currentWisdomLines();
    return true;
}

bool wisdomGrew(std::vector<std::string> *newLines)
{
    const std::vector<std::string> now = currentWisdomLines();
    std::vector<std::string> grown;
    std::set_difference(now.begin(), now.end(),
                        g_wisdomAtSetUp.begin(), g_wisdomAtSetUp.end(),
                        std::back_inserter(grown));
    const bool grew = !grown.empty();
    if (newLines) *newLines = std::move(grown);
    return grew;
}

}  // namespace lyradsp_test
