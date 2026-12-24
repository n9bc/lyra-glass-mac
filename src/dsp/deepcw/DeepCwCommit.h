// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md
//
// Lyra — Deep CW neural CW decoder: which decoded characters to commit.
//
// The CW Decoder and CW Skim both re-decode a rolling 6 s window and append
// each character to their text once.  Two questions, asked per window:
//
//   - newChars      which characters are not in the text yet?  A char's
//                   estimated time moves a little between windows, so this is
//                   decided by lining the window up with the chars already
//                   committed, not by time alone.
//   - settledByGap  which characters can't change any more?  Every char older
//                   than a guard, and (CW Decoder) a younger one as soon as
//                   the letter gap after it has been heard, if the keying is
//                   at the speed that gap is measured by.
//
// Pure functions: no model, no audio, no state.
#pragma once

#include <vector>

#include "dsp/deepcw/CwToneTracker.h"
#include "dsp/deepcw/DeepCwCtc.h"

namespace lyra::dsp {

// One decoded character: estimated audio time (s) and token id.
struct TimedChar {
    double t;
    int    id;
};

// Max shift of one char between windows (measured <=0.06 s once settled; an
// "EE" pair at 20 WPM is 0.24 s apart).
inline constexpr double kMatchTolS = 0.2;

// A window's CTC tokens as timed chars.  The window starts at `winStart` and
// is `windowS` long; `nTok` is the token table's size.
std::vector<TimedChar> timedChars(const CtcFrames& fr, double winStart,
                                  double windowS, int nTok);

// The chars of `decoded` that are not in `committed` yet, in order.
//
// `committed` — chars already emitted (time-ordered, recent ones only).
// `decoded`   — this window's chars (time-ordered).
// `settleTo`  — only chars at or before this time are eligible.
// `floorT`    — the newest committed char / silence boundary; a char that
//               lines up with nothing is new only if it is after this.
std::vector<TimedChar> newChars(const std::vector<TimedChar>& committed,
                                const std::vector<TimedChar>& decoded,
                                double settleTo, double floorT);

// Drop the committed chars a window starting at `winStart` can't show again.
void forgetBefore(std::vector<TimedChar>& committed, double winStart);

// Dit length (s) at `wpm`; 0 when the speed is unknown (0).
double ditSeconds(int wpm);

// The time up to which `decoded` has settled: `settleTo` (what the guard
// gives), moved on over each later char, in order, that is at least 0.3 s old
// and whose letter gap has been heard, up to the first char for which that
// doesn't hold.  A letter gap is 3 dits and the gap inside a letter 1, so a
// key-up of 2.5 dits after the char's own last element means the letter is
// complete; one still running at `audioEnd` counts.
//
// That is only true at the speed `ditS` stands for, which lags about 3 s
// behind when a slower station answers: its gaps inside a letter are then as
// long as the old letter gap.  So from the last pause before the char (5 dits)
// to the live edge the keying must fit `ditS`: a key-down as short as a dit
// (1.5 dits at most) and none too long for a dah (5 dits).  A short key-down
// that stands alone may be noise and shows no speed, unless it is the char's
// own.  When the keying doesn't fit, when none of the char's own was seen (a
// weak station under a strong one's on/off level; the nearest is the next
// letter's), or when `ditS` is 0, only the guard settles the char.
//
// `keyDown` — the window's key-down runs (CwToneTracker::analyse).
// `ditS`    — the sender's dit length (ditSeconds).
double settledByGap(const std::vector<TimedChar>& decoded,
                    const std::vector<CwToneTracker::KeyDown>& keyDown,
                    double winStart, double audioEnd, double ditS,
                    double settleTo);

}  // namespace lyra::dsp
