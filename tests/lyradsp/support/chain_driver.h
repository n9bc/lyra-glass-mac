// LyraDSP tests: the chain driver.  It opens a WDSP channel the way Lyra
// does, feeds it seeded input, records every fexchange0 call, and pins the
// process state a golden file depends on: FFTW wisdom, the NNR model paths
// and the working directory.
//
// Determinism rules (each one closes a way two runs could differ):
//  - Input comes from signal.h only, seeded per case.
//  - FPCR.FZ is cleared before OpenChannel; OpenChannel then sets it itself.
//  - EMNR post2 stays off: its comfort-noise generator is seeded from the
//    EMNR object's heap address (emnr.c:571).  Lyra's default turns it on
//    (src/wdsp_engine.cpp:780, :3926-3927); this is a test-scope exclusion,
//    not an engine change.
//  - The output buffer is zero-filled before every call, and each call
//    records the out_size channel.c:49-52 derives for the current geometry.
//    A zeroed guard region follows it; a nonzero sample past the tracked
//    out_size raises DriverError.
//  - dexchange releases the caller (iobuffs.c:598) before it copies the
//    input block out of the two-block ring (iobuffs.c:601), so before the
//    first call of every DSP block from block 2 on the driver sleeps
//    kBlockPaceMs.  Mid-stream events wait kEventSettleMs first.  Both are
//    margins against scheduling delay, not synchronization: every test that
//    drives a channel is registered RUN_SERIAL.
//  - Meters are never read: the DSP thread updates them asynchronously.
#pragma once

#include "chain_cases.h"

#include <cstdint>
#include <filesystem>
#include <functional>
#include <stdexcept>
#include <string>
#include <vector>

namespace lyradsp_test {

// A case the driver cannot run as specified (a geometry it cannot block, an
// output longer than the tracked out_size).  The runner reports it as a
// failure.
class DriverError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

// A channel's sizes and rates, with the sizes WDSP derives from them.
struct ChannelGeometry {
    int inSize;
    int dspSize;
    int inRate;
    int dspRate;
    int outRate;

    int dspInsize() const;      // channel.c:39-42
    int outSize() const;        // channel.c:49-52
    int callsPerBlock() const;  // dspInsize() / inSize; DriverError unless exact
};

inline constexpr int kRxChannel = 0;
inline constexpr int kRxDefaultInRate = 192000;
inline constexpr int kDspBlocks = 24;
inline constexpr int kBlockPaceMs = 2;
inline constexpr int kEventSettleMs = 50;

// Something the case does to a running channel.  It runs before the first
// call of DSP block `block` (>= 1), after kEventSettleMs, so the DSP thread
// has finished every released block and the change applies from the next
// one.  An event that changes a size or rate updates `geometry` to match, so
// the driver keeps tracking out_size.  A stop uses SetChannelState(ch, 0, 0)
// and the driver keeps calling, so the downslew runs inside fexchange0; a
// restart comes at least one whole block later.
struct BlockEvent {
    int block;
    std::function<void(int channel, ChannelGeometry &geometry)> apply;
};

struct RxCaseSpec {
    int inRate = kRxDefaultInRate;
    // Writes one call's input, `frames` interleaved I/Q pairs.
    std::function<void(double *iq, int frames)> fill;
    // The case's own setters, after the Lyra defaults and post2 off.
    std::function<void(int channel)> setters;
    std::vector<BlockEvent> events;
    // Capacity of the output buffer in complex samples; 0 means the opening
    // geometry's out_size.  A case whose events raise out_size sets it.
    int maxOutComplex = 0;
    // How many DSP blocks of fexchange0 calls to run.  A case that needs a
    // longer (or shorter) run than kDspBlocks sets it.
    int dspBlocks = kDspBlocks;
};

// Opens channel 0 with
//   OpenChannel(0, 1024, 4096, <inRate>, 48000, 48000, 0, 0, 0.010, 0.025, 0.0, 0.010, 1)
// then applyLyraRxDefaults(0, <inRate>), SetRXAEMNRpost2Run(0, 0), the
// case's setters and SetChannelState(0, 1, 0); runs spec.dspBlocks
// (kDspBlocks unless the case says otherwise) DSP blocks of fexchange0
// calls; then SetChannelState(0, 0, 1) (it times out after 100 ms on the
// feeding thread, as expected) and CloseChannel(0).  Nothing is recorded
// after the last call.  Throws DriverError.
CaseOutput runRxCase(const RxCaseSpec &spec);

// The setters WdspEngine::openRx1 pushes, in its order
// (src/wdsp_engine.cpp:1334-1383), with Lyra's default values.  The noise
// blanker (create_nobEXT) sits outside the channel and is skipped.  inRate
// is the channel's input rate, which SetRXAAGCThresh takes as its noise-
// bandwidth rate (src/wdsp_engine.cpp:4093-4095).  pushMode false skips
// applyModeFilter (SetRXAMode, RXASetPassband).
void applyLyraRxDefaults(int channel, int inRate, bool pushMode = true);

// Pins the process for a reproducible run, in order: the working directory
// holds no override file; SetNNRModelPathSlot(i, "") for i = 0..3;
// <wisdomDir>/wdspWisdom01 exists; fftw_import_wisdom_from_filename on it
// returns 1; WDSPwisdom("<wisdomDir>/") returns 0 (it imports and never
// rebuilds); then remembers FFTW's wisdom lines.  A false return (with *err
// set) means exit 2.  It never writes the wisdom file.
bool setUpProcess(const std::filesystem::path &wisdomDir, std::string *err);

// The wisdom lines FFTW holds now that it did not hold at setUpProcess (a
// sorted-set difference).  True when there are any: some plan was measured
// that the pinned wisdom does not cover, so the run is not reproducible.
bool wisdomGrew(std::vector<std::string> *newLines);

// Files in the working directory that would change what WDSP computes:
// wdsp_nnr_0..3.bin (nnet.c:50-62), calculus (emnr.c:376) and zetaHat.bin
// (emnr.c:393, readZetaHat at :211-214).  Returns the names present.
std::vector<std::string> overrideFilesInCwd();

// SetNNRModelPathSlot(i, "") for every slot, so NNR loads its built-in
// models and never a file from the working directory (nnet.c:1081-1082).
void clearNnrModelPaths();

// "<dir>/" with exactly one trailing separator, as WDSPwisdom concatenates
// the file name onto it (wisdom.c:50).  Empty for an empty path.
std::string wisdomDirArg(const std::filesystem::path &dir);

}  // namespace lyradsp_test
