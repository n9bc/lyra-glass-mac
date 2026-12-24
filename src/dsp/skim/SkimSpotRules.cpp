#include "dsp/skim/SkimSpotRules.h"

#include <cmath>
#include <iterator>
#include <regex>
#include <sstream>

namespace lyra::dsp::skim {

namespace {
constexpr long long kConfirmWindowMs = 5 * 60 * 1000;   // two hearings within 5 min
constexpr long long kSpotLifetimeMs  = 10 * 60 * 1000;  // spot lasts 10 min after last heard
constexpr double    kSameStationHz   = 150.0;           // one station, even across neighbouring channels

// Callsign shape: a 1-3 character prefix with a letter in it, a digit, a 1-4
// letter suffix, optionally /something.  Rejects CQ, TEST, 5NN, 73 and the like.
bool looksLikeCall(const std::string& w) {
    static const std::regex re(R"(^(?=[A-Z0-9]{0,2}[A-Z])[A-Z0-9]{1,3}[0-9][A-Z]{1,4}(/[A-Z0-9]{1,4})?$)");
    if (!std::regex_match(w, re)) return false;
    // A contest exchange with its gaps missed ("5NN5TU"; ENN and TNN are 5NN
    // with dits lost).  No real prefix is 5NN, ENN or TNN.
    for (const char* x : {"5NN", "ENN", "TNN"})
        if (w.compare(0, 3, x) == 0) return false;
    return true;
}

// "KM6HBSE" is KM6HB with the next letters run on: the same call with one to
// three letters added at the end.
bool isRunOnOf(const std::string& longer, const std::string& shorter) {
    if (longer.size() <= shorter.size() || longer.size() - shorter.size() > 3) return false;
    if (longer.compare(0, shorter.size(), shorter) != 0) return false;
    for (size_t i = shorter.size(); i < longer.size(); ++i)
        if (longer[i] < 'A' || longer[i] > 'Z') return false;
    return true;
}

// "A5TB" is AA5TB with its first letter lost: the same call with one or two
// characters missing at the front.
bool isHeadLostOf(const std::string& shorter, const std::string& longer) {
    if (longer.size() <= shorter.size() || longer.size() - shorter.size() > 2) return false;
    return longer.compare(longer.size() - shorter.size(), shorter.size(), shorter) == 0;
}

// `copy` is `call` garbled: letters run on at the end, or lost at the front.
bool isGarbleOf(const std::string& copy, const std::string& call) {
    return isRunOnOf(copy, call) || isHeadLostOf(copy, call);
}
}

SkimSpotRules::SkimSpotRules(std::function<bool(const std::string&)> k,
                             std::function<bool(const std::string&)> p)
    : isKnown_(std::move(k)), hasRealPrefix_(std::move(p)) {}

void SkimSpotRules::heard(double freqHz, float snrDb, const std::string& text, long long nowMs) {
    if (transmitting_) return;
    std::istringstream in(text);
    std::string w;
    while (in >> w) {
        // Deep CW sometimes misses a short word gap and glues the CQ or TEST
        // that follows a call onto it ("N6XGCQ").  Unless the whole word is a
        // Known call, take the call in front.
        const bool known = isKnown_ && isKnown_(w);
        if (!known) {
            // 5NN can never end a call, so it comes off unconditionally.
            for (const char* tail : {"CQ", "TEST", "5NN"}) {
                const std::string t(tail);
                if (w.size() > t.size() && w.compare(w.size() - t.size(), t.size(), t) == 0
                    && looksLikeCall(w.substr(0, w.size() - t.size()))) {
                    w.resize(w.size() - t.size());
                    break;
                }
            }
        }
        if (looksLikeCall(w)) hearCall(w, freqHz, snrDb, nowMs);
    }
}

void SkimSpotRules::hearCall(const std::string& call, double freqHz, float snrDb, long long nowMs) {
    const bool known = isKnown_ && isKnown_(call);
    // A garbled copy (run on, or first letters lost) of a call heard here
    // more often is a hearing of that call.
    if (!known) {
        if (const std::string real = realFormNear(call, freqHz, nowMs); !real.empty()) {
            hearCall(real, freqHz, snrDb, nowMs);
            return;
        }
    }
    // Already spotted: refresh it, and move it to the strongest channel.
    for (SkimSpot& sp : spots_) {
        if (sp.call != call) continue;
        sp.lastHeardMs = nowMs;
        ++spotHearings_[call];
        if (std::fabs(freqHz - sp.freqHz) > kSameStationHz || snrDb > sp.snrDb) {
            sp.freqHz = freqHz;
            sp.snrDb  = snrDb;
        }
        return;
    }
    if (known) {
        spots_.push_back({call, freqHz, snrDb, nowMs});
        spotHearings_[call] = 1;
        return;
    }
    // A decode error that still has a callsign's shape ("12TU", "44W") has
    // no real DXCC prefix.
    if (hasRealPrefix_ && !hasRealPrefix_(call)) return;
    // ...and the other way round: garbled copies heard here before the call
    // itself count as its hearings, once the call has been heard more often
    // than they have (a copy cut short, KA1I for KA1IS, must not take them).
    const int mine = hearingsNear(call, freqHz, nowMs) + 1;
    auto& hs = pending_[call];
    for (auto it = pending_.begin(); it != pending_.end();) {
        if (it->first != call && isGarbleOf(it->first, call)
            && mine > hearingsNear(it->first, freqHz, nowMs)) {
            auto& runOn = it->second;
            for (auto h = runOn.begin(); h != runOn.end();) {
                if (std::fabs(h->freqHz - freqHz) <= kSameStationHz) { hs.push_back(*h); h = runOn.erase(h); }
                else ++h;
            }
            if (runOn.empty()) { it = pending_.erase(it); continue; }
        }
        ++it;
    }
    for (const Hearing& h : hs) {
        if (nowMs - h.ms <= kConfirmWindowMs && std::fabs(freqHz - h.freqHz) <= kSameStationHz) {
            const bool earlierStronger = h.snrDb > snrDb;
            spots_.push_back({call, earlierStronger ? h.freqHz : freqHz,
                              earlierStronger ? h.snrDb : snrDb, nowMs});
            spotHearings_[call] = hearingsNear(call, freqHz, nowMs) + 1;
            pending_.erase(call);
            return;
        }
    }
    hs.push_back({freqHz, snrDb, nowMs});
}

std::string SkimSpotRules::realFormNear(const std::string& call, double freqHz, long long nowMs) const {
    // The real form must have been heard here more often than `call`;
    // otherwise `call` may be the real one and the other the garble.
    std::string best;
    int most = hearingsNear(call, freqHz, nowMs);
    auto consider = [&](const std::string& c) {
        if (!isGarbleOf(call, c)) return;
        if (const int n = hearingsNear(c, freqHz, nowMs); n > most) { most = n; best = c; }
    };
    for (const SkimSpot& sp : spots_) consider(sp.call);
    for (const auto& [c, hs] : pending_) consider(c);
    return best;
}

int SkimSpotRules::hearingsNear(const std::string& call, double freqHz, long long nowMs) const {
    for (const SkimSpot& sp : spots_)
        if (sp.call == call) {
            if (std::fabs(sp.freqHz - freqHz) > kSameStationHz) return 0;
            const auto n = spotHearings_.find(call);
            return n == spotHearings_.end() ? 1 : n->second;
        }
    const auto it = pending_.find(call);
    if (it == pending_.end()) return 0;
    int n = 0;
    for (const Hearing& h : it->second)
        if (nowMs - h.ms <= kConfirmWindowMs && std::fabs(h.freqHz - freqHz) <= kSameStationHz) ++n;
    return n;
}

void SkimSpotRules::tick(long long nowMs) {
    std::erase_if(spots_, [&](const SkimSpot& sp) {
        if (nowMs - sp.lastHeardMs <= kSpotLifetimeMs) return false;
        spotHearings_.erase(sp.call);
        return true;
    });
    for (auto it = pending_.begin(); it != pending_.end();) {
        std::erase_if(it->second, [&](const Hearing& h) { return nowMs - h.ms > kConfirmWindowMs; });
        it = it->second.empty() ? pending_.erase(it) : std::next(it);
    }
}

std::vector<SkimSpot> SkimSpotRules::spots() const { return spots_; }

}  // namespace lyra::dsp::skim
