// Lyra — CW keyer element pump (#105 CW-3a). See CwKeyer.h.

#include "CwKeyer.h"

#include "platform/thread_priority.h"

#include <QDebug>

#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstring>
#include <utility>

namespace lyra::tx {

using clock = std::chrono::steady_clock;

CwKeyer::CwKeyer(BitFn keyFn, BitFn pttFn, StateFn onState, TextFn onText)
    : keyFn_(std::move(keyFn)),
      pttFn_(std::move(pttFn)),
      onStateFn_(std::move(onState)),
      onTextFn_(std::move(onText)) {
    th_ = std::thread([this] { run(); });
}

CwKeyer::~CwKeyer() {
    {
        std::lock_guard<std::mutex> lk(m_);
        stop_  = true;
        abort_ = true;
        queue_.clear();
        pending_.clear();
    }
    cv_.notify_all();
    if (th_.joinable())
        th_.join();
}

void CwKeyer::emitTextLocked() {
    if (!onTextFn_)
        return;
    std::string pend;
    pend.reserve(pending_.size());
    for (const auto& pc : pending_)
        pend += pc.glyph;
    onTextFn_(committedText_, pend);
}

bool CwKeyer::send(const std::string& text, int wpm, int weightPct, Gap before,
                   const void* owner) {
    PendingChar msg;
    msg.owner = owner;
    msg.kind  = PendingChar::Kind::Whole;
    msg.wpm   = wpm;
    msg.elems = cwTextToElements(text, wpm, weightPct);
    if (msg.elems.empty())
        return false;
    // The list has no gap for a space at its start (at its end it does).
    msg.before = std::isspace(static_cast<unsigned char>(text.front())) ? Gap::Word : before;
    {
        std::lock_guard<std::mutex> lk(m_);
        if (stop_)
            return false;
        pending_.push_back(std::move(msg));
    }
    cv_.notify_all();
    return true;
}

void CwKeyer::space(int wpm, const void* owner) {
    {
        std::lock_guard<std::mutex> lk(m_);
        if (stop_ || (pending_.empty() && (!inRun_ || abort_)))
            return;
        PendingChar gap;
        gap.kind = PendingChar::Kind::Whole;
        gap.wpm  = wpm;
        gap.owner = owner;
        pending_.push_back(std::move(gap));
    }
    cv_.notify_all();
}

void CwKeyer::pushChar(char c, int wpm, int weightPct) {
    {
        std::lock_guard<std::mutex> lk(m_);
        if (stop_)
            return;
        pending_.push_back(PendingChar{std::string(1, c), wpm, weightPct, false, false});
        emitTextLocked();
    }
    cv_.notify_all();
}

bool CwKeyer::backspacePending() {
    std::lock_guard<std::mutex> lk(m_);
    // The last letter, past the messages behind it.
    const auto last = std::find_if(pending_.rbegin(), pending_.rend(), [](const PendingChar& pc) {
        return pc.kind == PendingChar::Kind::Letter; });
    if (last == pending_.rend())
        return false;                       // nothing editable — the tail is on the air
    const auto next = pending_.erase(std::next(last).base());
    // The last letter of a queued message: the gap before it goes with it.
    if (next != pending_.begin() && std::prev(next)->kind == PendingChar::Kind::Join)
        pending_.erase(std::prev(next));
    emitTextLocked();
    return true;
}

void CwKeyer::clearPending() {
    std::lock_guard<std::mutex> lk(m_);
    if (pending_.empty())
        return;
    pending_.clear();
    emitTextLocked();
}

void CwKeyer::abort() {
    {
        std::lock_guard<std::mutex> lk(m_);
        abort_ = true;
        queue_.clear();
        pending_.clear();
        callSent_.clear();
        callWindowDone_ = true;
        if (!committedText_.empty()) {
            committedText_.clear();
            emitTextLocked();               // CWX Esc: clear the line
        }
    }
    cv_.notify_all();
}

void CwKeyer::dropFrom(const void* owner) {
    {
        std::lock_guard<std::mutex> lk(m_);
        const auto theirs = std::remove_if(pending_.begin(), pending_.end(),
            [owner](const PendingChar& pc) { return pc.owner == owner; });
        if (theirs != pending_.end()) {
            pending_.erase(theirs, pending_.end());
            if (std::none_of(pending_.begin(), pending_.end(),
                             [](const PendingChar& pc) { return pc.callsign; })) {
                callSent_.clear();
                callWindowDone_ = true;
            }
            emitTextLocked();
        }
        if (inRun_ && airOwner_ == owner) {
            queue_.clear();
            cut_ = true;                    // the element that is going is out of the list
        }
    }
    cv_.notify_all();
}

void CwKeyer::run() {
    // An ordinary thread wakes up to 5 ms late for an edge on an idle Mac, and later
    // on a busy one.  The work at an edge is far less than the 0.6 ms that a 5 ms
    // period asks for.  While this thread waits for m_, macOS lends whoever holds it
    // a higher priority.  Does nothing on Windows.
    if (!lyra::platform::promoteCurrentThreadToRealTime(5'000'000))
        qWarning("CW keyer: %s, so its timing can be some ms off",
                 lyra::platform::realTimeSchedulingStatus());
    std::unique_lock<std::mutex> lk(m_);
    for (;;) {
        // Idle: wait for work (or shutdown).
        cv_.wait(lk, [this] { return stop_ || !queue_.empty() || !pending_.empty(); });
        if (stop_)
            return;

        // A fresh run begins. abort_ may be stale-true from a prior
        // aborted run; clear it for this one.
        abort_   = false;
        committedText_.clear();
        holdAnnounced_ = false;
        busy_.store(true, std::memory_order_relaxed);
        bool typeAhead = false;             // ≥1 staged char committed this run → bridge applies
        bool runFirst  = true;              // no leading gap before the run's first mark
        bool wordGap   = false;             // next committed char uses inter-word (7·dit) gap
        bool keyed     = false;             // something was keyed: a message behind it needs a gap
        bool gapPlayed = false;             // and that ended with a word gap of its own
        bool afterWhole = false;            // and it was a message, not a letter
        bool rested    = false;             // held since `restFrom`: that much of the gap is over
        auto restFrom  = clock::now();
        int  lastWpm   = 20;                // WPM of the last committed char (bridge length)

        inRun_ = true;
        airOwner_ = nullptr;
        cut_   = false;
        cv_.wait(lk, [this] { return !held_ || abort_ || stop_; });

        lk.unlock();
        if (onStateFn_) onStateFn_(true);
        if (!pttFn_(true)) abort();         // hold cwx_ptt for the run
        lk.lock();

        // Absolute-deadline element walk (jitter does not accumulate).
        auto deadline = clock::now();
        // What is left of a message's gap, after a rest in terminal mode.
        const auto gapLeft = [&](int gapUs) {
            if (rested)
                gapUs -= static_cast<int>(std::min<long long>(gapUs,
                    std::chrono::duration_cast<std::chrono::microseconds>(deadline - restFrom).count()));
            return gapUs;
        };
        for (;;) {
            if (abort_ || stop_)
                break;

            if (queue_.empty()) {
                // The element list has no trailing gap, so the last element
                // played was a MARK — release the key before any inter-
                // character space / bridge so the carrier is never held
                // keyed-down while we wait (that was a stuck-tone tail).
                lk.unlock();
                keyFn_(false);
                lk.lock();
                if (abort_ || stop_)
                    break;
                if (std::exchange(cut_, false)) {   // what is behind it is spaced from here
                    deadline  = clock::now();
                    gapPlayed = false;
                    rested    = false;
                }

                if (!pending_.empty()) {
                    // Commit one staged character → elements.  This is
                    // the point a character moves from editable to
                    // on-the-air (CWX kbufnew → element fifo).
                    PendingChar pc = pending_.front();
                    pending_.pop_front();
                    airOwner_ = pc.owner;
                    if (pc.kind == PendingChar::Kind::Join) {
                        if (keyed) {
                            wordGap  = true;
                            runFirst = false;
                        }
                        continue;
                    }
                    if (pc.kind == PendingChar::Kind::Whole) {
                        const int gapUs = !keyed || gapPlayed ? 0
                            : gapLeft((wordGap || pc.before == Gap::Word ? 7 : 3) * cwDitUs(pc.wpm));
                        if (gapUs > 0)
                            queue_.push_back({false, gapUs});
                        queue_.insert(queue_.end(), pc.elems.begin(), pc.elems.end());
                        gapPlayed = pc.elems.empty() || !pc.elems.back().key;
                        if (!pc.elems.empty()) {
                            keyed      = true;
                            afterWhole = true;
                            runFirst   = false;    // a letter typed behind it is spaced
                        }
                        wordGap   = false;
                        rested    = false;
                        continue;
                    }
                    typeAhead = true;
                    lastWpm   = pc.wpm;
                    committedText_ += pc.glyph;
                    if (pc.callsign) {
                        callSent_ += pc.glyph;
                        bool moreCall = false;
                        for (const auto& rest : pending_)
                            if (rest.callsign) { moreCall = true; break; }
                        if (!moreCall && !callWindowDone_) {
                            callWindowDone_ = true;
                            if (onCallFn_ && !callSent_.empty())
                                onCallFn_(callSent_);
                        }
                    }
                    emitTextLocked();

                    if (pc.glyph == " " || pc.glyph == "\t") {
                        wordGap = true;     // a typed space → next letter gets the 7·dit gap
                        continue;           // the space itself keys nothing
                    }

                    const int ditUs = cwDitUs(pc.wpm);
                    int gapUs = runFirst ? 0
                              : (pc.prosign ? 1 : (wordGap ? 7 : 3)) * ditUs;
                    if (gapPlayed)
                        gapUs = 0;
                    else if (afterWhole || (pc.queued && wordGap))
                        gapUs = gapLeft(gapUs);
                    afterWhole = false;
                    wordGap   = false;
                    runFirst  = false;
                    gapPlayed = false;
                    rested    = false;
                    keyed     = true;
                    if (gapUs > 0)
                        queue_.push_back({false, gapUs});   // key already released above
                    const std::string body = (pc.glyph.size() > 1)
                        ? (std::string("|") + pc.glyph + "|")
                        : pc.glyph;
                    auto elems = cwTextToElements(body, pc.wpm, pc.weight);
                    queue_.insert(queue_.end(), elems.begin(), elems.end());
                    continue;
                }

                // Terminal hold: the letters already queued are done.
                // Keep cwx_ptt up (do not drop and re-key) until more
                // text arrives, the switch turns off, or 30 s pass.
                if (holdAfter_) {
                    if (!holdAnnounced_) {
                        holdAnnounced_ = true;
                        DrainFn cb = onDrainFn_;
                        lk.unlock();
                        if (cb) cb();
                        lk.lock();
                    }
                    if (abort_ || stop_ || !holdAfter_)
                        break;
                    if (!rested) {
                        rested   = true;
                        restFrom = deadline;
                    }
                    if (!queue_.empty() || !pending_.empty()) {
                        holdAnnounced_ = false;
                        deadline = clock::now();
                        continue;
                    }
                    const bool more = cv_.wait_for(lk, std::chrono::seconds(30), [this] {
                        return abort_ || stop_ || !holdAfter_
                            || !queue_.empty() || !pending_.empty();
                    });
                    if (abort_ || stop_ || !holdAfter_)
                        break;
                    if (!queue_.empty() || !pending_.empty()) {
                        holdAnnounced_ = false;
                        deadline = clock::now();
                        continue;
                    }
                    if (!more) {
                        holdAfter_ = false;
                        DrainFn to = onHoldTimeoutFn_;
                        lk.unlock();
                        if (to) to();
                        lk.lock();
                        break;
                    }
                    continue;
                }

                // Nothing pending. A plain send()/macro message ends the
                // instant it drains (unchanged — cwx_ptt drops now, the
                // gateware spacing hang covers the carrier tail). A type-
                // ahead run holds cwx_ptt open for just ONE inter-character
                // space (WPM-adaptive): a keystroke within it continues the
                // run seamlessly, otherwise the over ends promptly. The key
                // is already released, so the wait is silent — no long tail.
                if (!typeAhead)
                    break;
                const auto bridge = std::chrono::microseconds(3 * cwDitUs(lastWpm));
                const bool got = cv_.wait_for(lk, bridge, [this] {
                    return abort_ || stop_ || !pending_.empty();
                });
                if (abort_ || stop_ || !got)
                    break;
                // Keep `deadline` continuous so the inter-character gap the
                // next commit inserts stays exactly 3 dits from the last mark.
                continue;
            }

            CwElement e = queue_.front();
            queue_.erase(queue_.begin());

            lk.unlock();
            if (!keyFn_(e.key)) abort();    // cwx = mark/space
            lk.lock();

            deadline += std::chrono::microseconds(e.durationUs);
            // Interruptible hold until this element's deadline.
            cv_.wait_until(lk, deadline, [this] { return abort_ || stop_ || cut_; });
        }

        const bool aborted = abort_ || stop_;
        inRun_ = false;
        lk.unlock();
        keyFn_(false);                      // ensure key released
        pttFn_(false);                      // drop cwx_ptt (gateware hang covers tail)
        if (onStateFn_) onStateFn_(false);
        lk.lock();

        busy_.store(false, std::memory_order_relaxed);
        abort_ = false;
        if (aborted) {
            // abort() already flushed queue_/pending_/committedText_ and
            // emitted the empty line.  What is pending now came after it, and
            // starts a run of its own.
            queue_.clear();
            committedText_.clear();
        } else if (pending_.empty()) {
            // Clean drain, nothing waiting — the type-ahead line is spent
            // (all on the air). Reset the display for the next over.
            if (!committedText_.empty()) {
                committedText_.clear();
                emitTextLocked();
            }
        }
        // Else: the operator started typing again during teardown — leave
        // pending_ intact; the outer loop restarts a fresh run (which
        // clears committedText_ at the top) so no keystroke is lost.
        if (stop_)
            return;
    }
}

void CwKeyer::setHeld(bool on) {
    {
        std::lock_guard<std::mutex> lk(m_);
        held_ = on;
    }
    cv_.notify_all();
}

void CwKeyer::setHoldAfter(bool on) {
    {
        std::lock_guard<std::mutex> lk(m_);
        holdAfter_ = on;
    }
    cv_.notify_all();
}

void CwKeyer::setDrainFn(DrainFn fn) {
    std::lock_guard<std::mutex> lk(m_);
    onDrainFn_ = std::move(fn);
}

void CwKeyer::setHoldTimeoutFn(DrainFn fn) {
    std::lock_guard<std::mutex> lk(m_);
    onHoldTimeoutFn_ = std::move(fn);
}

void CwKeyer::setCallsignFn(CallFn fn) {
    std::lock_guard<std::mutex> lk(m_);
    onCallFn_ = std::move(fn);
}

std::vector<CwKeyer::PendingChar>
CwKeyer::parseAtoms(const std::string& text, bool callsign,
                    int wpm, int weight) const {
    std::vector<PendingChar> out;
    int speed = std::clamp(wpm, 5, 100);
    const int wt = std::clamp(weight, 10, 90);
    bool inPro = false;
    std::string pro;
    for (unsigned char raw : text) {
        const char ch = static_cast<char>(std::toupper(raw));
        if (inPro) {
            if (ch == '|') {
                if (!pro.empty())
                    out.push_back(PendingChar{pro, speed, wt, callsign, false});
                inPro = false;
                pro.clear();
                continue;
            }
            if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') continue;
            if (!std::isalnum(static_cast<unsigned char>(ch))
                && std::strchr(".,?/+=-():;\"'@!&", ch) == nullptr)
                continue;
            pro.push_back(ch);
            continue;
        }
        if (ch == '|') { inPro = true; pro.clear(); continue; }
        if (ch == '<') { speed = std::max(5, speed - 5); continue; }
        if (ch == '>') { speed = std::min(100, speed + 5); continue; }
        if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
            out.push_back(PendingChar{" ", speed, wt, callsign, false});
            continue;
        }
        if (!std::isalnum(static_cast<unsigned char>(ch))
            && std::strchr(".,?/+=-():;\"'@!&", ch) == nullptr)
            continue;
        out.push_back(PendingChar{std::string(1, ch), speed, wt, callsign, false});
    }
    if (!pro.empty())
        out.push_back(PendingChar{pro, speed, wt, callsign, false});
    return out;
}

void CwKeyer::queueMessage(const std::string& prefix, const std::string& call,
                           const std::string& suffix, int wpm, int weightPct,
                           const void* owner) {
    auto pre  = parseAtoms(prefix, false, wpm, weightPct);
    auto mid  = parseAtoms(call,   true,  wpm, weightPct);
    auto post = parseAtoms(suffix, false, wpm, weightPct);
    {
        std::lock_guard<std::mutex> lk(m_);
        if (stop_)
            return;
        for (auto* part : {&pre, &mid, &post})
            for (auto& pc : *part) {
                pc.queued = true;
                pc.owner  = owner;
            }
        if (!pre.empty() || !mid.empty() || !post.empty()) {
            PendingChar join;
            join.kind = PendingChar::Kind::Join;
            join.owner = owner;
            pending_.push_back(std::move(join));
        }
        for (auto& pc : pending_)
            pc.callsign = false;
        callSent_.clear();
        callWindowDone_ = mid.empty();
        pending_.insert(pending_.end(), pre.begin(), pre.end());
        pending_.insert(pending_.end(), mid.begin(), mid.end());
        pending_.insert(pending_.end(), post.begin(), post.end());
        emitTextLocked();
    }
    cv_.notify_all();
}

bool CwKeyer::correctCall(const std::string& call, int wpm, int weightPct) {
    auto neu = parseAtoms(call, true, wpm, weightPct);
    for (auto& pc : neu)
        pc.queued = true;
    std::string want;
    for (const auto& a : neu) want += a.glyph;
    auto up = [](std::string s) {
        for (char& c : s)
            c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
        return s;
    };
    CallFn fire;
    std::string fired;
    bool ok = false;
    {
        std::lock_guard<std::mutex> lk(m_);
        std::size_t idx = 0;
        bool found = false;
        for (; idx < pending_.size(); ++idx) {
            if (pending_[idx].callsign) { found = true; break; }
        }
        if (!found)
            return false;
        for (auto& pc : neu)
            pc.owner = pending_[idx].owner;     // still that message
        const std::string sent = up(callSent_);
        const std::string w = up(want);
        if (!sent.empty()) {
            if (w.compare(0, sent.size(), sent) != 0)
                return false;
            std::string left = sent;
            while (!left.empty() && !neu.empty()) {
                const std::string g = up(neu.front().glyph);
                if (left.size() < g.size() || left.compare(0, g.size(), g) != 0)
                    return false;
                left.erase(0, g.size());
                neu.erase(neu.begin());
            }
            if (!left.empty())
                return false;
        }
        pending_.erase(std::remove_if(pending_.begin(), pending_.end(),
                                      [](const PendingChar& pc) { return pc.callsign; }),
                       pending_.end());
        if (idx > pending_.size())
            idx = pending_.size();
        pending_.insert(pending_.begin() + static_cast<std::ptrdiff_t>(idx),
                        neu.begin(), neu.end());
        if (neu.empty() && !callSent_.empty() && !callWindowDone_) {
            callWindowDone_ = true;
            fire = onCallFn_;
            fired = callSent_;
        }
        emitTextLocked();
        ok = true;
    }
    if (fire && !fired.empty())
        fire(fired);
    cv_.notify_all();
    return ok;
}

}  // namespace lyra::tx
