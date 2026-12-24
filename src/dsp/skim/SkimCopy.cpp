#include "dsp/skim/SkimCopy.h"

#include <utility>

namespace lyra::dsp::skim {

namespace {
// How far behind the last decoded window's settled text a letter may still be
// new: the shorter context there can miss a letter near the end.
constexpr double kLookBackS = 1.0;
// Letters this far apart, the first gone from the window that has the second,
// are two words even though no window showed the space.
constexpr double kPauseS = 2.0;
}

std::string SkimCopy::append(const std::vector<TimedChar>& fresh, double winStart,
                             const std::vector<std::string>& tokens) {
    std::string text;
    for (const TimedChar& c : fresh) {
        const std::string& tok = tokens[size_t(c.id)];
        const bool space = tok == " ";
        if (!space && c.t <= settledS_ - kLookBackS) continue;
        if (!space && !lastSpace_ && winStart > committedT_ && c.t - committedT_ > kPauseS) text += ' ';
        committed_.push_back(c);
        committedT_ = c.t;
        if (space && lastSpace_) continue;
        text += tok;
        lastSpace_ = space;
    }
    return text;
}

std::string SkimCopy::passed(double endS, const std::vector<std::string>& tokens) {
    // Characters that were too young when last decoded: later windows decode
    // them again, better, for as long as they hold them.
    const double winStart = endS - kWindowS;
    if (winStart <= settledS_) return {};
    return append(newChars(committed_, lastDecode_, winStart, committedT_), winStart, tokens);
}

std::string SkimCopy::decoded(double endS, std::vector<TimedChar> chars, double guardS,
                              const std::vector<std::string>& tokens) {
    std::string text = passed(endS, tokens);
    const double winStart = endS - kWindowS;
    // Only now: passed() lines lastDecode_ up with these.
    forgetBefore(committed_, winStart);
    text += append(newChars(committed_, chars, endS - guardS, committedT_), winStart, tokens);
    lastDecode_ = std::move(chars);
    lastEndS_ = endS;
    settledS_ = endS - guardS;
    return text;
}

}  // namespace lyra::dsp::skim
