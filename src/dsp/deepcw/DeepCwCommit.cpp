// SPDX-License-Identifier: MIT
// Copyright (C) 2026 Brent Crier (N9BC) - part of Lyra (GPLv3+) per NOTICE.md

#include "dsp/deepcw/DeepCwCommit.h"

#include <algorithm>
#include <limits>

namespace lyra::dsp {

namespace {
constexpr double kGapMinAgeS = 0.3;         // a younger char can still change
constexpr double kGapDits    = 2.5;         // key-up that ends a letter (3 dits as sent,
                                            // 1 inside a letter)
constexpr double kSpikeLeadS = 0.10;        // a char's time is this long before its
                                            // last element ends (0.07-0.14 measured)
constexpr double kPauseDits  = 5.0;         // key-up that may be a change of station
                                            // (a word gap is 7 dits)
constexpr double kDitMax     = 1.5;         // longest dit, or gap inside a letter, in dits
                                            // of the tracked speed
constexpr double kSpaceS     = 0.10;        // a word space's time is at most this long after
                                            // its letter's (0.03-0.08 measured)
constexpr double kDahMax     = 5.0;         // longest dah (3 as sent, over 4 by hand)

// The keying after one window's chars, in seconds.
class Gaps {
public:
    Gaps(const std::vector<CwToneTracker::KeyDown>& keyDown, double winStart,
         double audioEnd, double ditS)
        : runs_(keyDown), winStart_(winStart), audioEnd_(audioEnd), ditS_(ditS) {}

    // Whether the letter gap after the char at `t` has been heard: its own
    // last element, at the speed `ditS`, and then a long enough key-up.  The
    // first one may be too short (letters sent close together, noise in the
    // gap); a later one settles the char too, being the end of a later letter.
    // `next` is the next letter's time, infinite if there is none.
    bool heardAfter(double t, double next) const {
        // A run ending before this is an earlier element of the char.
        const double lastEnds = t + kSpikeLeadS - std::max(0.05, 0.4 * ditS_);
        size_t last = 0;
        while (last < runs_.size() && up(last) < lastEnds) ++last;
        if (last == runs_.size()) return false;
        // Nearer to the next letter's: the char's own keying wasn't seen.
        if (up(last) - kSpikeLeadS > 0.5 * (t + next)) return false;
        if (!atSpeed(last)) return false;
        for (size_t i = last; i < runs_.size(); ++i)
            if (gapAfter(i) >= kGapDits * ditS_) return true;
        return false;
    }

private:
    double down(size_t i) const { return winStart_ + runs_[i].start / double(CwToneTracker::kSr); }
    double up(size_t i) const { return winStart_ + runs_[i].end / double(CwToneTracker::kSr); }
    double gapAfter(size_t i) const { return (i + 1 < runs_.size() ? down(i + 1) : audioEnd_) - up(i); }

    // Whether the keying around a char's last element `own` is at the speed
    // `ditS`: from the last pause before it to the live edge there is a run as
    // short as a dit, and none too long for a dah.  At a slower speed even the
    // dits are longer.  A short run standing alone may be noise: it counts only
    // as the char's own element or beside another run, as in a letter.
    bool atSpeed(size_t own) const {
        size_t at = own;
        while (at > 0 && gapAfter(at - 1) < kPauseDits * ditS_) --at;
        bool dit = false;
        for (size_t i = at; i < runs_.size(); ++i) {
            const double len = up(i) - down(i);
            if (len > kDahMax * ditS_) return false;
            const bool whole = runs_[i].start > 0 && up(i) < audioEnd_ - 1e-6;
            const bool keyed = i == own || (i > at && gapAfter(i - 1) <= kDitMax * ditS_) ||
                               (i + 1 < runs_.size() && gapAfter(i) <= kDitMax * ditS_);
            dit = dit || (whole && keyed && len <= kDitMax * ditS_);
        }
        return dit;
    }

    const std::vector<CwToneTracker::KeyDown>& runs_;
    double winStart_, audioEnd_, ditS_;
};
}  // namespace

std::vector<TimedChar> timedChars(const CtcFrames& fr, double winStart,
                                  double windowS, int nTok) {
    std::vector<TimedChar> out;
    const int denom = std::max(1, fr.T);
    for (size_t i = 0; i < fr.ids.size(); ++i) {
        const int id = fr.ids[i];
        if (id <= 0 || id >= nTok) continue;
        out.push_back({winStart + (static_cast<double>(fr.frames[i]) / denom) * windowS, id});
    }
    return out;
}

// Successive windows re-decode the same audio, and a char's estimated time
// moves a little each time.  Committing by time alone (everything older than
// a boundary) therefore emits a char twice when it moves back across the
// boundary, or never when it moves forward across it.  Instead, line the new
// decode up with the chars already committed and return only the new ones.
std::vector<TimedChar> newChars(const std::vector<TimedChar>& committed,
                                const std::vector<TimedChar>& decoded,
                                double settleTo, double floorT) {
    // 1. Anchor: match decoded chars to committed ones by identity and time,
    //    in order.  The last match marks where already-committed text ends.
    size_t j = 0;                       // next committed char to consider
    int lastMatch = -1;                 // index in `decoded` of the last match
    for (size_t i = 0; i < decoded.size() && decoded[i].t <= settleTo; ++i) {
        for (size_t m = j; m < committed.size(); ++m) {
            if (committed[m].t > decoded[i].t + kMatchTolS) break;
            if (committed[m].id == decoded[i].id &&
                committed[m].t >= decoded[i].t - kMatchTolS) {
                j = m + 1;
                lastMatch = static_cast<int>(i);
                break;
            }
        }
    }

    // 2. After the anchor: a char that sits where an unconfirmed committed
    //    char sits is the model revising that char (e.g. "B" -> "C") — it
    //    can't be un-emitted, so skip it rather than add a second char.
    //    Anything else after the anchor and after floorT is new.  A decoded
    //    char before the anchor that matched nothing is an insertion into
    //    text already shown; also skipped.
    std::vector<TimedChar> out;
    for (size_t i = static_cast<size_t>(lastMatch + 1);
         i < decoded.size() && decoded[i].t <= settleTo; ++i) {
        bool revised = false;
        for (size_t m = j; m < committed.size(); ++m) {
            if (committed[m].t > decoded[i].t + kMatchTolS) break;
            if (committed[m].t >= decoded[i].t - kMatchTolS) {
                j = m + 1;
                revised = true;
                break;
            }
        }
        if (!revised && decoded[i].t > floorT) {
            out.push_back(decoded[i]);
            floorT = decoded[i].t;
        }
    }
    return out;
}

void forgetBefore(std::vector<TimedChar>& committed, double winStart) {
    committed.erase(committed.begin(),
                    std::find_if(committed.begin(), committed.end(),
                                 [&](const TimedChar& c) {
                                     return c.t >= winStart - kMatchTolS;
                                 }));
}

double ditSeconds(int wpm) {
    return wpm > 0 ? 1.2 / wpm : 0.0;                   // PARIS
}

double settledByGap(const std::vector<TimedChar>& decoded,
                    const std::vector<CwToneTracker::KeyDown>& keyDown,
                    double winStart, double audioEnd, double ditS,
                    double settleTo) {
    if (ditS <= 0.0) return settleTo;
    const Gaps gaps(keyDown, winStart, audioEnd, ditS);
    for (size_t i = 0; i < decoded.size(); ++i) {
        const double t = decoded[i].t;
        if (t <= settleTo) continue;
        size_t next = i + 1;
        while (next < decoded.size() && decoded[next].t <= t + kSpaceS) ++next;
        const double nextT = next < decoded.size() ? decoded[next].t : std::numeric_limits<double>::infinity();
        if (audioEnd - t < kGapMinAgeS || !gaps.heardAfter(t, nextT)) break;
        settleTo = t;
    }
    return settleTo;
}

}  // namespace lyra::dsp
