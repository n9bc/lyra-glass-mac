# LyraDSP Phase 0 mapping — Baseline

**Project:** Lyra, macOS DSP library LyraDSP (design `docs/superpowers/specs/2026-11-24-lyradsp-design.md`)
**Status:** signed 2026-11-24 (section 12)
**Operator:** the Q1a signer (git user `op`), standing for Rick's (N8SDR) agreement (design ledger, Rule 1)
**Implementor:** Claude (Anthropic)
**Started:** 2026-11-24
**Reference:** TAPR `OpenHPSDR-wdsp` at `e69de50d1d702216098019013899ad87534c64e0`, directory `wdsp 2.11/Source`
(`version.c:9` = 211). Citations below are relative to that directory.
**Governing rules:** `docs/RULES.md` Rules 1, 4, 6, 8, 9, 12, 13, 19, 20, 24; the design ledger
`docs/architecture/lyradsp_design.md` ("How the rules apply")
**Plan:** `docs/superpowers/plans/2026-11-24-lyradsp-phase0-1.md`, Tasks 1–6

---

## 1. Scope

Phase 0 ports no DSP block (design section 9), so this document has no block entries and the phase has no Rule 23
checkpoint. It covers:

1. moving the Mac's shipping WDSP dylib from 2.00 to 2.11 at the pinned commit (declared deviation D2);
2. re-deriving the eSSB Coach model and its RXA mirror from 2.11;
3. the LyraDSP test harness, the reference runner, and the pinned FFTW wisdom file;
4. the FPCR inheritance check (design section 6).

Signing this document is the Rule 13 green light for the files in section 2, and only those. Each commit still needs
an explicit "commit it" (Rule 12).

## 2. Files

| File | Change | Plan task |
|---|---|---|
| `src/dsp/coach/RxaAgcModel.h` | Remove `RxaState::bp1Position`; add `rxaBp1Run`, `rxaBp1Position`; cite 2.11 | 1 |
| `src/dsp/coach/RxaAgcModel.cpp` | 2.11 bp1 rule; SNBA no longer NaN; 2.11 citations (`:43` and `:61-86` included) | 1 |
| `src/wdsp_engine.cpp` | Coach mirror: drop `coachRxa_.bp1Position = 1` (`:3947`); comments cite 2.11 (`:3944`, and the Coach block `:5366-5432`, including `:5368-5370`, `:5381`, `:5383`, `:5419-5421`) | 1 |
| `scratch/test_essb_coach.cpp` | Replace the 2.00 `rxa_latency:*` cases (`:960-991`) with the 2.11 table | 1 |
| `tools/build_wdsp_macos.sh` | Default `WDSP_TAG` "wdsp 2.11"; pin and fetch `e69de50…` from `WDSP_UPSTREAM`; check version 211; explicit `-ffp-contract=on`; four more required exports | 2 |
| `third_party/wdsp_posix/include/malloc.h` | New: stands in for `<malloc.h>` (`nnrbypass.c:27`) | 2 |
| `third_party/wdsp_posix/include/Windows.h` | Comment only: "WDSP 2.00 … 74 translation units" becomes 2.11 / 81 | 2 |
| `docs/MACOS_BUILD.md` | 2.11 text, the pin, the 81 translation units, the one unresolved name (`:32-35`, `:140-147`, `:157`) | 2 |
| `CMakeLists.txt` | Comment at `:1036-1041` (NNR is no longer Windows-only); `if(APPLE) add_subdirectory(tests/lyradsp) endif()` after `:1805` | 2, 3 |
| `cmake/LyraWdsp211.cmake` | New: locate and check the 2.11 tree; `lyra_add_wdsp211_library()`; the public `wdsp.h` copy | 3 |
| `src/lyradsp/wdsp_static_prefix.h` | New: forced-include header for static builds of the 2.11 sources | 3 |
| `src/lyradsp/wdsp_entry_points.inc` | New: the 177 entry-point names, one X-macro line each | 3 |
| `tests/lyradsp/**` | New: harness CMake, FPCR test, entry-point test, source-check project, runner, chain driver, golden I/O, `expect_exit.cmake`, exchange-timing and wisdom-growth tests, Coach probe and placement test | 3, 4, 5 |
| `tests/lyradsp/data/wdspWisdom01` | New: the pinned FFTW wisdom file (generated, about 50 KB) | 4 |
| `docs/architecture/lyradsp_design.md` | D1 confirmation (before Task 1); Phase 0 results and bench in the Rule 19 entry | 6 |
| `docs/superpowers/specs/2026-11-24-lyradsp-design.md` | D1 confirmation date on the 3.2 item 1 amendment note (before Task 1) | — |
| `docs/architecture/lyradsp_phase0_mapping.md` | This document: the "Completion (Rule 20)" section after the bench | 6 |

Tasks 1 and 2 land as one commit, so the 2.11 Coach model and the 2.11 engine arrive, and revert, together.

Nothing else changes. If a task finds it needs another file, it stops and asks first.

## 3. Reference components

| Component | Reference (2.11) | Lyra side in Phase 0 |
|---|---|---|
| The whole engine | `wdsp 2.11/Source/*.c` (81 files) | The dylib built by `tools/build_wdsp_macos.sh`, loaded as today through `WdspNative::load()` (`src/wdsp_native.cpp:199-296`) |
| bp1 placement | `RXA.c:948-968` (`RXAbp1Position`), `RXA.c:970-987` (`RXAbp1Set`), `RXA.c:405` | `rxaBp1Run`, `rxaBp1Position`, `rxaPostAgcLatencySamples` in `src/dsp/coach/RxaAgcModel.cpp` |
| EMNR position setter | `emnr.c:1351-1360` | Coach mirror in `WdspEngine::pushNrState` (`src/wdsp_engine.cpp:3912-3952`) |
| RXA processing order | `RXA.c:650-699` (`xrxa`) | Cited by the Coach model; unchanged engine |
| Exchange timing | Two DSP blocks of output delay: `iobuffs.c:409-416` (one prefilled block, `DSP_MULT` 2 at `comm.h:110`) and `main.c:46-47` (`dexchange` before `xrxa`); `iobuffs.c:465` (`fexchange0`) | Unchanged; checked by the exchange-timing test |
| FTZ | `channel.c:100`, after `build_channel` at `:92` | Unchanged; the FPCR test records how Darwin threads start |

## 4. Threading

Unchanged from today. The 2.11 engine starts the same threads through the shim's `_beginthread` (a detached
`pthread_create`, `third_party/wdsp_posix/include/process.h:31-47`), raised to `QOS_CLASS_USER_INTERACTIVE` by the
shim's `avrt.h`:
- `wdspmain`, one per channel, started by `OpenChannel` and again by each rebuild setter (`SetType`,
  `SetInputBuffsize`, `SetDSPBuffsize`, `SetInputSamplerate`, `SetDSPSamplerate`, `SetOutputSamplerate`,
  `channel.c:156-238`);
- `flushChannel`, per channel (`iobuffs.c:422`);
- analyzer work on GCD (`analyzer.c:1074`, `:1076`) and its send-buffer threads;
- `doPSCorrChange` (`calcc.c:1082`).

New in 2.11 and reachable from Lyra: NNR runs inline on the channel's DSP thread (`nnr.c:346-370`, `:589-616`); it
starts no thread.

## 5. Queue topology

Unchanged: the iobuffs rings and semaphores (`iobuffs.c`), and rmatchV's rings. Phase 0 adds no queue.

## 6. State machines

Unchanged in the engine: channel state, flush and drain, and the rebuild setters. One model changes on the Lyra side:
the Coach mirror stops forcing bp1 after the AGC, because 2.11 places bp1 by `RXAbp1Position` on every run or position
change (`amd.c:275`, `anf.c:177,237`, `anr.c:177,236`, `emnr.c:1321,1356`, `nnr.c:760`, `snb.c:590`, `RXA.c:917`).

## 7. Call sites

Unchanged: the two seams, `src/wdsp_native.{h,cpp}` (`WdspApi`) and `src/wire/wdspcalls.{h,cpp}`, and the startup
sequence in `src/main.cpp:1675-1793` (`load`, `resolve_wdsp_calls`, `ensureWisdom`, `openRx1`, `create_xmtr`,
`create_rnet`). With 2.11:
- 177 names resolve; `SetPSDeadlockMinFrac` stays null and `resolve_wdsp_calls()` still reports it as its one miss;
- `SetRXANNRRun`, `SetRXANNRMaskFloor` and `SetRXANNRModel` resolve, so `nnrAvailable()` turns true
  (`src/wdsp_engine.cpp:3954-3957`) and the NNR control takes effect.

## 8. Declared deviations

| # | Deviation | Covered by |
|---|---|---|
| D2 | The Mac's shipping WDSP moves from 2.00 to 2.11 | The Q1a sign-off (design ledger) |

No Rule 11 variation and no default-on fix lands in Phase 0.

## 9. Parity classes

None: Phase 0 ports no block. The reference runner it builds is what Phases 1–6 compare against. Compared cases run
with EMNR post2 off: its comfort-noise generator is seeded from the EMNR object's heap address (`emnr.c:571`), so its
output differs from run to run even on the stock dylib.

## 10. Rollback

Revert the Tasks 1–2 commit: the script then builds `wdsp 2.00` again, from the same pinned checkout (the repository
keeps every version as a directory), and the Coach model returns to its 2.00 rule with it. The harness's dylib tests expect
2.11 and would then fail, so a full rollback reverts every Phase 0 commit, newest first.

## 11. Open questions

None blocking. Reported separately, not fixed in Phase 0, because each would change the stock reference:
- `GetPixels`: Lyra's typedef has a fifth parameter that WDSP has never taken (`src/wdsp_native.h:261-263`).
- The shim's `Interlocked*` functions are 64-bit, and `analyzer.c` passes them a 32-bit `dispatcher`, so
  `InterlockedAnd` clears the next field, `ss` (`analyzer.c:1089-1762`, eleven sites). Lyra's `n_stch = 1` keeps the
  impact low.

## 12. Sign-off

| Date | Section | Sign-off | Notes |
|---|---|---|---|
| 2026-11-24 | §1–11 | ✅ the Q1a signer (git user `op`), for Rick too | Signed in session with the approval of the Phase 0–1 plan |
