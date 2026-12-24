// Lyra — CW Skim: one channel's text, put together from overlapping windows.
//
// The decoder pool decodes a channel's last 6 s about every 2 s.  SkimCopy
// takes each window's characters and says what to append to the channel's text,
// so that every character comes out once and in order, whichever windows were
// decoded.  Windows are lined up by newChars(), as in the main CW Decoder
// (src/dsp/deepcw/DeepCwCommit.h).  Beyond that:
//
//   - a window that isn't decoded (gate closed, over budget, replaced by a
//     newer one) loses nothing the next decoded window still holds, and
//     characters the last decoded window had but were too young to settle come
//     out once the audio has moved on past them;
//   - a letter that turns up well behind the settled text is not added: with
//     the skim's low keying gate, noise now and then gives a stray letter, a
//     different one in each window;
//   - spaces: never two in a row, none at the start, and one between two
//     transmissions too far apart for any window to show the gap.
//
// No model, no audio, no lock: the pool keeps one per channel.
#pragma once
#include <string>
#include <vector>

#include "dsp/deepcw/DeepCwCommit.h"

namespace lyra::dsp::skim {

class SkimCopy {
public:
    static constexpr double kWindowS = 6.0;

    // A window ending at `endS` was decoded to `chars` (time-ordered; ids
    // index `tokens`).  Returns the text to append: its new characters older
    // than `guardS`.
    std::string decoded(double endS, std::vector<TimedChar> chars, double guardS,
                        const std::vector<std::string>& tokens);

    // A window ending at `endS` came by but was not decoded (gate closed, or
    // the channel over budget).  Returns the text to append.
    std::string passed(double endS, const std::vector<std::string>& tokens);

    // End of the last decoded window (audio seconds).
    double lastDecodedS() const { return lastEndS_; }

private:
    std::string append(const std::vector<TimedChar>& fresh, double winStart,
                       const std::vector<std::string>& tokens);

    std::vector<TimedChar> committed_;       // recent characters already in the text
    std::vector<TimedChar> lastDecode_;      // everything the last decoded window had
    double lastEndS_   = -1e9;
    double settledS_   = -1e9;               // that window's end less the guard
    double committedT_ = 0;                  // time of the newest committed character
    bool   lastSpace_  = true;               // the text is empty or ends in a space
};

}  // namespace lyra::dsp::skim
