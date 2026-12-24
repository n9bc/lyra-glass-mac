# LyraDSP — design ledger

The Rule 1 / Rule 19 design ledger for LyraDSP, the macOS DSP library extracted from WDSP 2.11.

- **Design:** `docs/superpowers/specs/2026-11-24-lyradsp-design.md` (approved 2026-11-24). Where this ledger and the
  design disagree, the design is the authority and this ledger is corrected.
- **Algorithm review:** `docs/wdsp-review/README.md` (finding numbers below are from it).
- **Reference for parity:** TAPR WDSP 2.11 source (`TAPR/OpenHPSDR-wdsp`), built with the POSIX shim in
  `third_party/wdsp_posix`. The Rule 1 reference stays the one `docs/RULES.md` names (version 2.10.3.13); WDSP 2.11
  as the parity baseline is itself a declared deviation (D2 below).

## Rule 1 sign-off (Q1a)

| | |
|---|---|
| Decision | **Q1a:** one Rule 1 sign-off covers every phase. Rules 4, 6 and 23 apply per phase, not per block. |
| Signed | 2026-11-24, by the operator (git user `op`), **standing for Rick's (N8SDR) agreement**. |
| Claude | Agreed 2026-11-24 (Claude Opus 5.5). |
| Not done | The set was not routed to Rick first (Q1 option c was not chosen). This sign-off does not amend `docs/RULES.md` (§F). |
| Platform | **Q2a:** tuned for M5, runs on all Apple Silicon (M1 and later), macOS 15 or later. |

The sign-off was given before any LyraDSP code was written. It covers exactly the declared deviations D1–D5 below.

## Declared deviations (the Q1a set)

**D1. LyraDSP replaces WDSP on macOS.** Windows and Linux keep upstream WDSP unchanged. LyraDSP exports WDSP's own C
interface: the 177 entry points in design Appendix A with identical C signatures, the public `RESAMPLE` and `EER`
layouts the ported ChannelMaster touches, `GetWDSPVersion()` = 211, and identical `fexchange0` / iobuffs timing.

*Amended 2026-11-24, before any code:* the design first said 178. Lyra's seams declare 178 names, but
`SetPSDeadlockMinFrac` exists in no TAPR WDSP version and stays null on both backends, as on the 2.00 dylib today (its
call site checks for null, `src/ps/PsFsm.cpp:181`). Where Lyra's own declaration differs from WDSP's (`GetPixels`, the
opaque resampler and EER pointers, `GetPSDisp`), the linked backend casts exactly as `dlsym` does today (design 3.2
item 1). Confirmed by the signer on 2026-11-24, with the Phase 0–1 plan.

**D2. WDSP 2.11 is the parity baseline.** Windows ships a 2.10 `wdsp.dll` and the Rule 1 reference is version
2.10.3.13. This includes Phase 0 moving the Mac's shipping WDSP dylib from 2.00 to 2.11 (`tools/build_wdsp_macos.sh`,
`WDSP_TAG`).

**D3. The default-on fixes**, each verified in `docs/wdsp-review` with a compiled harness:

| # | Fix | Phase |
|---|---|---|
| 0 | EMNR: lower clamp + relative floor + hold on silent frames (all three pieces) | 3 |
| 7 | nob/nobII: skip-update censoring, flagged-fraction step guard, median seeding; with the `pushNbState` threshold mapping (design 3.5 item 5) | 3 |
| 14 | rmatch loop averaging in seconds, not callbacks | 2 |
| 15 | rmatch `xaamav` divide-by-zero guard | 2 |
| 11 | impulse cache locking (no fix switch) | 2 |
| 10 | `make_nbp` deletion loop | 2 |
| 12 | fircore crossfade on filter exchange, in the review's form (below) | 2 |
| 6 | NB2 look-ahead: mode 0 uses the causal path (about 0.5 ms instead of 25.5 ms) | 3 |
| 4 | nobII live-signal slews | 3 |
| 2 | SNB stable AR fit | 3 |
| 8 | WBFM de-emphasis setter takes effect; squelch band-pass | 3 |
| 13 | double-pole CW filter as exact recursion | 3 |
| 17 | DEXP retrigger and setter dropout | 5 |
| 19 | PureSignal rejected-fit state | 5 |
| 18 | phase rotator: stop zeroing state (state part only) | 5 |
| 20, 21 | analyzer boxcar reset; Rosenfell `det_offset` | 4 |

**#12's approved form:** a complementary raised cosine (g_old + g_new = 1); fade length set in time, about 5 ms
(256 samples at 48 kHz), spanning several blocks when the block is small; a third mask set, or calc and flip held off
until the fade ends; pending updates coalesced to the latest; no fade on the re-plan paths (create, setNc, setSize,
setBuffers). Not the finding's one-block fade. The fade length is internal, with no new setter. Outside fade blocks the
output is identical to the switched-off path. For setMp the builder decides (skip the fade or accept a brief comb) and
records the choice here.

**Policy that comes with D3:** algorithm upgrades are opt-in modes outside this set (#3+#5, #1, #16, #9 each need their
own design, approval and ledger entry). A latency cut is default-on only if it is in the table above (today #6); any
other latency cut is a new default-on fix needing its own approval, and its latency goes into the eSSB Coach model.

**D4. Rule 11 structural and threading variations:**
- atomic parameter swaps and an off-thread reclaim queue, in place of `csDSP` (design 5.3);
- the iobuffs handoff on lock-free single-producer, single-consumer rings and Mach semaphores, in place of WDSP's Win32
  semaphores and critical sections, with identical token counts and ordering (5.3);
- vDSP in place of FFTW, with unsupported FFT sizes padded only for convolution (5.4);
- the impulse cache kept in memory behind a lock, with `save/read_impulse_cache` returning success and doing nothing
  (5.4);
- `WDSPwisdom` and `wisdom_get_status` returning success and doing nothing, from Phase 7, when FFTW leaves the build
  (5.1);
- NNR's recurrent core on Core ML, inline, on the compute unit a measured spike picks (5.5).

**D5. Parity classes and tolerances** (design section 8):

| Class | Blocks | Pass rule |
|---|---|---|
| L: linear, float32 | convolution filters, resamplers, panel, analyzer FFT path | max error ≤ −100 dBFS against the reference |
| D: double, FFT backend changed | EMNR spectra, filter design | max relative error ≤ 1e-9 |
| S: state machines / decisions | AGC, squelches, DEXP/VOX, blanker flags | Test signals kept ≥ 1 dB from every threshold. Decision events match within ±1 sample. Output ≤ −80 dB elsewhere |
| C: threshold-sensitive or chaotic | EMNR estimator behaviour, PureSignal fits | Over ≥ 20 seeds, the metric stays within 0.2 dB / 5% of the reference distribution |
| N: neural | NNR core | FP32: per-frame error ≤ −60 dB against `nnet.c`. FP16: allowed only if SI-SDR on the test set stays within 0.1 dB of `nnet.c` |
| F: fixed blocks | any block with a D3 fix | Its own class outside the fixed case. In the fixed case it reproduces the measurement in `docs/wdsp-review/harnesses/h<id>`, which becomes a regression test |

Class F's switched-off clause (with its fix switched off it passes its own class in every case, until Phase 7) goes
with the fix switches, which are a Claude call approved with the design, not part of D5.

## Recorded with the design (not deviations)

- **Precision policy** (operator decision): float32 for bulk vector data; double for recursive state, coefficient
  design, statistics and control loops (design section 6 table).
- **FTZ matches WDSP** (Claude call, approved with the design): set on the `OpenChannel` caller only; each DSP thread
  keeps the FP mode stock WDSP gives it when the thread starts, at `OpenChannel` or at a rebuild setter. Phase 0 checks
  how Darwin pthreads inherit FPCR.FZ.
- The other calls approved with the design are listed in its section 12.

## Needs its own approval before code

Anything outside D1–D5, each with its own ledger entry first:
- an opt-in mode (design section 7 item 2);
- a new default-on fix or latency cut;
- a changed tolerance;
- a threading or structural variation not listed in D4;
- an interface symbol beyond those Lyra's ported code already calls (design 3.2 item 5).

## How the rules apply (approved with the design)

- **Per phase (Q1a):** each phase opens with a Rule 19 entry below and a Rule 6 mapping document
  (`docs/architecture/lyradsp_phase<N>_mapping.md`) signed by the same signer as Q1a. Phases 1–6 also open with a
  signed Rule 23 checkpoint section in `PARITY_CHECKPOINTS.md` (a sub-section per block; D3 fixes as 🔴 rows citing
  this sign-off). Phases 0 and 7 port no block and have no checkpoint.
- **Rule 4:** one HL2 bench session closes each phase. Inside a phase, blocks land one per commit, behind their
  reference tests, with the `Parity-checked:` trailer.
- **Rule 9:** read-first, one block at a time, per block; its bench step is the per-phase bench.
- **Rules 12 and 13:** a phase's signed mapping document is the green light for the files it lists. Every commit still
  needs an explicit "commit it".
- **Rollback:** Phases 1–6 flip the launch-time backend selector (default: stock WDSP 2.11 until cut-over); Phase 0
  and Phase 7 revert their commits. `LYRADSP_FIXES_OFF` isolates one fix (all but #11) for a bench until Phase 7.
- **Rule 8:** native TX blocks stay behind `LYRADSP_NATIVE_TX` (default OFF) until a TX/PureSignal bench passes.

## Phase entries (Rule 19)

One entry per phase, written when the phase starts: its intent, its reference citations and any approved variation.

### Phase 0 — Baseline

- **Opened:** 2026-11-24, with the Phase 0–1 plan (`docs/superpowers/plans/2026-11-24-lyradsp-phase0-1.md`). Code
  starts once the mapping document (`docs/architecture/lyradsp_phase0_mapping.md`) is signed.
- **Intent.** Move the Mac's shipping WDSP dylib from 2.00 to 2.11 at a pinned commit, and re-derive the eSSB Coach
  model from 2.11. Build what later phases test against: the reference runner, the test harness, and the FPCR
  inheritance check. No DSP block is ported, so the phase has no parity checkpoint (design section 9).
- **Reference.** TAPR `OpenHPSDR-wdsp` at `e69de50d1d702216098019013899ad87534c64e0` ("Release Version 2.11 (NNR
  model 1)", 2026-10-15), directory `wdsp 2.11/Source`. Upstream has no tags, and the earlier 2.11 commits lack
  `nnr_model_1.c`, so only this commit holds the complete tree.
- **Citations** (opened while drafting, Rule 24):
  - `version.c:9`: `const int version = 211;`
  - `channel.c:75-101` (`OpenChannel`): `build_channel` at `:92` starts the DSP thread (`post_main_build` `:60-66`,
    `start_thread` `:31-35`, `_beginthread` `:33`) before the FZ write at `:100`, which acts on the calling thread only.
  - `RXA.c:948-968` (`RXAbp1Position`): bp1 goes after the AGC only when a post-AGC EMNR/ANR/ANF runs, none runs
    before it, and the NNR bypass is off. `RXA.c:970-987` (`RXAbp1Set`) applies it; `RXA.c:405` creates bp1 with run 0.
  - `emnr.c:1351-1360` (`SetRXAEMNRPosition`): calls `RXAbp1Set` and no longer forces bp1's position.
  - `RXA.c:650-699` (`xrxa`): adds `xnnrbypin`, the NNR-bypass branch, and `xnnr` at positions 0 and 1.
  - Two DSP blocks of output delay, unchanged from 2.00: `iobuffs.c:409-416` prefills one output block (`DSP_MULT`
    = 2, `comm.h:110`), and `main.c:46-47` runs `dexchange`, which hands out the previous block, before `xrxa`.
  - `emnr.c:571`: EMNR's post2 comfort-noise generator is seeded from the object's heap address, so its output
    differs from run to run. Lyra turns post2 on by default (`src/wdsp_engine.cpp:780`, `:3926-3927`). Compared test
    cases therefore run with post2 off.
- **Variation.** D2 only (the 2.00 → 2.11 move). No Rule 11 variation and no default-on fix.
- **Preliminary results** (planning scouts, 2026-11-24; Phase 0 turns each into a committed test):
  - A Darwin pthread or GCD worker started by a thread with FPCR.FZ = 1 starts with FZ = 0 (M5, macOS 27.2.1). Every
    stock DSP thread therefore runs with FTZ off, and LyraDSP's default (design section 6) matches it.
  - 2.11 compiles under the shim with one added header (`malloc.h`, for `nnrbypass.c:27`). 177 of the seams' 178 names
    resolve; `SetPSDeadlockMinFrac` stays null, as today (D1 amendment).
  - NNR becomes live on the Mac, because `SetRXANNRRun`, `SetRXANNRMaskFloor` and `SetRXANNRModel` now resolve.
  - The cached impulse functions are unchanged from 2.00 (`fir.c` FIR and MP caches; `fcurve.c` `fc_impulse`), so an
    `impulse_cache.dat` written by 2.00 stays valid under 2.11.
- **Results:** _filled in when Phase 0 closes (plan Task 6)._
