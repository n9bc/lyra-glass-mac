#include "dsp/skim/SkimDecoderPool.h"

#include <algorithm>
#include <utility>

#include "dsp/deepcw/DeepCwCommit.h"
#include "dsp/deepcw/DeepCwCtc.h"
#include "dsp/deepcw/DeepCwModel.h"

namespace lyra::dsp::skim {

namespace {
constexpr int    kRate      = 3200;
constexpr int    kWindow    = int(SkimCopy::kWindowS) * kRate;
constexpr double kWindowS   = SkimCopy::kWindowS;
constexpr float  kToneHz    = 600.0f;
constexpr float  kToneSpan  = 60.0f;
constexpr float  kKeyingMin = 4.0f;   // keying contrast (p90/p10) a window needs to be decoded
// ...and to give a WPM: below this the keying envelope of a weak signal breaks
// up and its timing reads 40-60 WPM (the main CW Decoder's gate).
constexpr float  kWpmKeyingMin = 9.0f;
// Over budget (Options::maxChannels): a channel counts as copying while it has
// copied two or more characters within this much audio, and is given this many
// windows before it is judged on its copy.
constexpr double kCopyingS  = 10.0;
constexpr int    kTrialTries = 3;
}

SkimDecoderPool::SkimDecoderPool() : SkimDecoderPool(Options{}) {}
SkimDecoderPool::SkimDecoderPool(Options o) : opt_(o) {}

SkimDecoderPool::~SkimDecoderPool() {
    { std::lock_guard<std::mutex> lk(mx_); stop_ = true; }
    cv_.notify_all();
    for (auto& t : threads_) t.join();
}

bool SkimDecoderPool::loadModel(const std::string& dir, const std::string& stem) {
    if (ready()) return true;
    for (int i = 0; i < std::max(1, opt_.workers); ++i) {
        auto m = std::make_unique<DeepCwModel>();
        if (!m->load(dir, stem)) { lastError_ = m->lastError(); models_.clear(); return false; }
        models_.push_back(std::move(m));
    }
    for (int i = 0; i < int(models_.size()); ++i) threads_.emplace_back([this, i] { worker(i); });
    return true;
}

void SkimDecoderPool::push(int channel, const float* audio, int n) {
    std::unique_lock<std::mutex> lk(mx_);
    Chan& c = chans_[channel];
    if (c.ring.empty()) c.ring.assign(kWindow, 0.f);
    if (n >= kWindow) { std::copy(audio + n - kWindow, audio + n, c.ring.begin()); }
    else {
        std::move(c.ring.begin() + n, c.ring.end(), c.ring.begin());
        std::copy(audio, audio + n, c.ring.end() - n);
    }
    c.audioS += double(n) / kRate;
    c.sinceS += double(n) / kRate;
    if (c.sinceS < opt_.cadenceS || !ready()) return;
    c.sinceS = 0;
    // Over budget the window isn't decoded, but the channel's text still hears
    // that it went by: characters the last decoded window had, too young to
    // settle, come out now, not in front of whatever is decoded next.
    const bool decode = inBudget(channel);
    if (c.queued) {
        if (!decode) return;                       // the job waiting will do
        if (opt_.waitWhenBehind) {
            idle_.wait(lk, [&] { auto it = chans_.find(channel); return it == chans_.end() || !it->second.queued; });
            auto it = chans_.find(channel);
            if (it == chans_.end()) return;
        } else {
            for (Job& j : queue_)
                if (j.channel == channel) { j.window = c.ring; j.endS = c.audioS; }
            return;
        }
    }
    Chan& c2 = chans_[channel];
    c2.queued = true;
    queue_.push_back({channel, decode ? c2.ring : std::vector<float>{}, c2.audioS});
    cv_.notify_one();
}

void SkimDecoderPool::setStrength(int channel, float snrDb) {
    std::lock_guard<std::mutex> lk(mx_);
    chans_[channel].strength = snrDb;
}

bool SkimDecoderPool::inBudget(int channel) const {
    if (opt_.maxChannels <= 0) return true;
    // Copying channels first, then untried ones, then ones that copied
    // before (a station listening to its contact), then the rest; strongest
    // first within each; the channel id settles ties.
    auto rank = [](const Chan& c) {
        const int tier = c.audioS - c.lastCopyS <= kCopyingS ? 3
                       : c.tries < kTrialTries                ? 2
                       : c.lastCopyS > -1e8                   ? 1 : 0;
        return std::make_pair(tier, c.strength);
    };
    const auto me = chans_.find(channel);
    if (me == chans_.end()) return true;
    const auto mine = rank(me->second);
    int above = 0;
    for (const auto& [id, c] : chans_) {
        if (id == channel || c.removed) continue;
        const auto r = rank(c);
        if (r > mine || (r == mine && id < channel)) ++above;
        if (above >= opt_.maxChannels) return false;
    }
    return true;
}

void SkimDecoderPool::removeChannel(int channel) {
    std::lock_guard<std::mutex> lk(mx_);
    auto it = chans_.find(channel);
    if (it == chans_.end()) return;
    std::erase_if(queue_, [&](const Job& j) { return j.channel == channel; });
    if (it->second.busy) it->second.removed = true;   // the worker erases it when done
    else chans_.erase(it);
    idle_.notify_all();
}

void SkimDecoderPool::drain() {
    std::unique_lock<std::mutex> lk(mx_);
    idle_.wait(lk, [&] { return queue_.empty() && running_ == 0; });
}

void SkimDecoderPool::worker(int idx) {
    DeepCwModel& model = *models_[idx];
    std::unique_lock<std::mutex> lk(mx_);
    for (;;) {
        // Take the oldest job whose channel is not already being decoded, so
        // one channel's text always comes out in order.
        auto runnable = [&] {
            for (auto q = queue_.begin(); q != queue_.end(); ++q) {
                auto ch = chans_.find(q->channel);
                if (ch == chans_.end() || ch->second.busy == 0) return q;
            }
            return queue_.end();
        };
        cv_.wait(lk, [&] { return stop_ || runnable() != queue_.end(); });
        if (stop_) return;
        auto q = runnable();
        Job job = std::move(*q);
        queue_.erase(q);
        auto it = chans_.find(job.channel);
        if (it == chans_.end()) continue;
        Chan& c = it->second;
        c.queued = false;
        ++c.busy;
        if (!job.window.empty()) ++c.tries;
        SkimCopy copy = std::move(c.copy);     // no other job of this channel runs meanwhile
        ++running_;
        idle_.notify_all();                    // a waiting push() may queue again
        lk.unlock();
        int wpm = 0;
        const std::string text = job.window.empty() ? copy.passed(job.endS, model.tokens())
                                                    : decodeOne(model, job.window, job.endS, copy, wpm);
        if (!text.empty() && onText) onText(job.channel, text, wpm);
        lk.lock();
        if (auto c2 = chans_.find(job.channel); c2 != chans_.end()) {
            // Not job.endS: a gated window can bring out what an earlier one copied.
            if (std::count_if(text.begin(), text.end(), [](char ch) { return ch != ' '; }) >= 2)
                c2->second.lastCopyS = copy.lastDecodedS();
            c2->second.copy = std::move(copy);
        }
        --running_;
        auto it2 = chans_.find(job.channel);
        if (it2 != chans_.end() && --it2->second.busy == 0 && it2->second.removed) chans_.erase(it2);
        idle_.notify_all();
        cv_.notify_all();                      // that channel's next job may run now
    }
}

std::string SkimDecoderPool::decodeOne(DeepCwModel& m, const std::vector<float>& window,
                                       double endS, SkimCopy& copy, int& wpm) {
    std::vector<float> w = window;   // the model's front end may scratch on it
    CwToneTracker::ToneSearch s;
    s.centerHz = kToneHz; s.halfSpanHz = kToneSpan; s.wholeWindow = true;
    const float tone = m.lockTone(w.data(), kWindow, s);
    const CwToneTracker::Keying keying = m.keying(w.data(), kWindow, tone);
    if (keying.ratio < kKeyingMin) return copy.passed(endS, m.tokens());
    wpm = keying.ratio < kWpmKeyingMin ? 0 : int(keying.wpm + 0.5f);

    std::vector<float> logits;
    int T = 0, C = 0;
    if (!m.infer(w.data(), kWindow, logits, T, C)) return copy.passed(endS, m.tokens());
    const CtcFrames fr = greedyCtcFrames(logits.data(), T, C);
    return copy.decoded(endS, timedChars(fr, endS - kWindowS, kWindowS, int(m.tokens().size())),
                        opt_.guardS, m.tokens());
}

}  // namespace lyra::dsp::skim
