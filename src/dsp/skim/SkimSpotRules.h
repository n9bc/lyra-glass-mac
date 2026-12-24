// Lyra — CW Skim: Skim spot rules.
//
// Turns the text CW Skim decodes on each channel into Skim spots (see
// CONTEXT.md: Skim spot, Known call).  A call is spotted at once if it is a
// Known call, otherwise once it is heard twice on the same frequency within
// a few minutes and its prefix is a real DXCC prefix (the caller supplies
// that check; none given means every prefix counts).  Neighbouring channels
// (within 150 Hz) that decode the same call are one station: one spot, at the
// strongest channel.  Deep CW garbles calls: it runs the next letters on
// ("KM6HBSE" for KM6HB), loses the first letter or two ("A5TB" for AA5TB),
// and cuts calls short ("KA1I" for KA1IS).  A call heard within 150 Hz of
// another that it garbles in the first two ways counts as a hearing of that
// call, provided that call was heard there more often (so KA1I cannot take
// KA1IS's hearings).  Pure C++, no Qt; the caller supplies the clock.
#pragma once
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace lyra::dsp::skim {

struct SkimSpot {
    std::string call;
    double      freqHz      = 0;
    float       snrDb       = 0;
    long long   lastHeardMs = 0;
};

class SkimSpotRules {
public:
    // isKnownCall and hasRealPrefix may be called from any thread the caller
    // calls heard() on.
    explicit SkimSpotRules(std::function<bool(const std::string&)> isKnownCall,
                           std::function<bool(const std::string&)> hasRealPrefix = {});

    // Whole words decoded on the channel at freqHz (a word ends at a space).
    void heard(double freqHz, float snrDb, const std::string& text, long long nowMs);

    // While transmitting, CW Skim hears its own signal: nothing counts.
    void setTransmitting(bool on) { transmitting_ = on; }

    // Ages spots out 10 minutes after they were last heard, and forgets
    // unconfirmed hearings older than the confirm window.
    void tick(long long nowMs);

    std::vector<SkimSpot> spots() const;

private:
    struct Hearing { double freqHz; float snrDb; long long ms; };
    void hearCall(const std::string& call, double freqHz, float snrDb, long long nowMs);
    // The call heard within 150 Hz most often, and more often than `call`,
    // of which `call` is a garbled copy (the same call plus one to three
    // letters at the end, or less one or two at the front), or "".
    std::string realFormNear(const std::string& call, double freqHz, long long nowMs) const;
    // How often `call` was heard within 150 Hz: all its hearings since it was
    // spotted, or else its unconfirmed hearings in the confirm window.
    int hearingsNear(const std::string& call, double freqHz, long long nowMs) const;

    std::function<bool(const std::string&)> isKnown_;
    std::function<bool(const std::string&)> hasRealPrefix_;
    std::map<std::string, std::vector<Hearing>> pending_;   // unknown calls not yet spotted
    std::vector<SkimSpot> spots_;
    std::map<std::string, int> spotHearings_;               // hearings of each spotted call
    bool transmitting_ = false;
};

}  // namespace lyra::dsp::skim
