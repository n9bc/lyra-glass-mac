#include "dsp/skim/SkimWorker.h"

#include <chrono>
#include <utility>

namespace lyra::dsp::skim {

namespace {
constexpr size_t kRingFrames = size_t(1) << 20;   // ~11 s at 96k, ~5 s at 192k
constexpr size_t kChunk      = 8192;
// No IQ for this long is a stream that stopped, not one that comes in bursts:
// what comes next does not join on.
constexpr auto   kStall      = std::chrono::milliseconds(250);
}

SkimWorker::SkimWorker() : ring_(kRingFrames), joins_(kRingFrames), mask_(kRingFrames - 1) {}

SkimWorker::~SkimWorker() { setEnabled(false); }

void SkimWorker::setConfig(const Config& c) {
    std::lock_guard<std::mutex> lk(mx_);
    cfg_ = c;
}

void SkimWorker::setEnabled(bool on) {
    if (on == enabled_.load()) return;
    if (on) {
        tail_.store(head_.load());                 // start from fresh IQ
        {
            std::lock_guard<std::mutex> lk(mx_);
            stop_ = false;
            error_.clear();
        }
        state_.store(State::Loading);
        enabled_.store(true);
        thread_ = std::thread([this] { run(); });
        return;
    }
    enabled_.store(false);
    {
        std::lock_guard<std::mutex> lk(mx_);
        stop_ = true;
    }
    cv_.notify_all();
    if (thread_.joinable()) thread_.join();
    takeEngine().reset();                          // joins the decoder pool
    state_.store(State::Off);
}

void SkimWorker::setSpan(double centreHz, std::optional<Segment> span) {
    std::lock_guard<std::mutex> lk(mx_);
    spanSet_ = true;
    centreHz_ = centreHz;
    span_ = span;
}

void SkimWorker::setTransmitting(bool on) {
    std::lock_guard<std::mutex> lk(mx_);
    transmitting_ = on;
}

void SkimWorker::setKnownCall(std::function<bool(const std::string&)> isKnown) {
    std::lock_guard<std::mutex> lk(mx_);
    isKnown_ = std::move(isKnown);
    if (engine_) engine_->setKnownCall(isKnown_);
}

std::string SkimWorker::lastError() const {
    std::lock_guard<std::mutex> lk(mx_);
    return error_;
}

std::vector<SkimRow> SkimWorker::rows() const {
    std::shared_ptr<SkimEngine> e;
    { std::lock_guard<std::mutex> lk(mx_); e = engine_; }
    return e ? e->rows() : std::vector<SkimRow>{};
}

std::vector<SkimColumn> SkimWorker::columnsAfter(long long serial) const {
    std::shared_ptr<SkimEngine> e;
    { std::lock_guard<std::mutex> lk(mx_); e = engine_; }
    return e ? e->columnsAfter(serial) : std::vector<SkimColumn>{};
}

long long SkimWorker::columnSerial() const {
    std::lock_guard<std::mutex> lk(mx_);
    return engine_ ? engine_->columnSerial() : columnSerial_;
}

std::shared_ptr<SkimEngine> SkimWorker::takeEngine() {
    std::lock_guard<std::mutex> lk(mx_);
    if (engine_) columnSerial_ = engine_->columnSerial();
    return std::exchange(engine_, nullptr);
}

std::vector<SkimSpot> SkimWorker::spots() const {
    std::shared_ptr<SkimEngine> e;
    { std::lock_guard<std::mutex> lk(mx_); e = engine_; }
    return e ? e->spots() : std::vector<SkimSpot>{};
}

void SkimWorker::feed(const double* iq, int nframes, int iqRate) {
    if (!enabled_.load(std::memory_order_relaxed) || nframes <= 0) return;
    rate_.store(iqRate, std::memory_order_relaxed);
    size_t head = head_.load(std::memory_order_relaxed);
    const size_t tail = tail_.load(std::memory_order_acquire);
    const size_t room = ring_.size() - (head - tail);
    const size_t n = std::min(room, size_t(nframes));
    for (size_t i = 0; i < n; ++i, ++head) {
        ring_[head & mask_] = {float(iq[2 * i]), float(iq[2 * i + 1])};
        joins_[head & mask_] = i == 0 && droppedLast_;
    }
    head_.store(head, std::memory_order_release);
    droppedLast_ = n < size_t(nframes);
    if (droppedLast_) dropped_.fetch_add(nframes - long(n), std::memory_order_relaxed);
}

size_t SkimWorker::pop(std::complex<float>* out, size_t max, std::vector<int>& joins) {
    size_t tail = tail_.load(std::memory_order_relaxed);
    const size_t head = head_.load(std::memory_order_acquire);
    const size_t n = std::min(max, head - tail);
    joins.clear();
    for (size_t i = 0; i < n; ++i, ++tail) {
        out[i] = ring_[tail & mask_];
        if (joins_[tail & mask_]) joins.push_back(int(i));
    }
    tail_.store(tail, std::memory_order_release);
    return n;
}

void SkimWorker::run() {
    std::shared_ptr<SkimEngine> eng;
    int engRate = 0;
    bool spanApplied = false;
    double appliedCentre = 0;
    std::optional<Segment> appliedSpan;
    std::vector<std::complex<float>> buf(kChunk);
    std::vector<int> joins;
    std::optional<std::chrono::steady_clock::time_point> dry;   // since when no IQ has come

    for (;;) {
        Config cfg;
        bool spanSet, tx;
        double centre;
        std::optional<Segment> span;
        std::function<bool(const std::string&)> known;
        {
            std::unique_lock<std::mutex> lk(mx_);
            if (stop_) return;
            cfg = cfg_; spanSet = spanSet_; centre = centreHz_; span = span_;
            tx = transmitting_; known = isKnown_;
        }
        const int rate = rate_.load();
        if (rate <= 0 || !spanSet) {
            std::unique_lock<std::mutex> lk(mx_);
            cv_.wait_for(lk, std::chrono::milliseconds(50), [&] { return stop_; });
            continue;
        }
        if (!eng || engRate != rate) {
            state_.store(State::Loading);
            takeEngine();
            eng.reset();
            SkimEngine::Options o;
            { std::lock_guard<std::mutex> lk(mx_); o.columnSerial = columnSerial_; }
            o.iqRate = rate;
            o.workers = cfg.workers;
            o.waitWhenBehind = cfg.waitWhenBehind;
            o.spectrumReversed = cfg.spectrumReversed;
            o.hasRealPrefix = cfg.hasRealPrefix;
            o.startMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::system_clock::now().time_since_epoch()).count();
            auto e = std::make_shared<SkimEngine>(o);
            if (!e->loadModel(cfg.modelDir, cfg.modelStem)) {
                state_.store(State::NoModel);
                std::unique_lock<std::mutex> lk(mx_);
                error_ = e->lastError();
                cv_.wait(lk, [&] { return stop_; });   // stays off until switched off and on
                return;
            }
            e->setKnownCall(known);
            eng = e;
            engRate = rate;
            spanApplied = false;
            tail_.store(head_.load());                // drop IQ queued while loading
            std::lock_guard<std::mutex> lk(mx_);
            engine_ = eng;
        }
        if (!spanApplied || centre != appliedCentre || span.has_value() != appliedSpan.has_value()
            || (span && (span->lowHz != appliedSpan->lowHz || span->highHz != appliedSpan->highHz))) {
            if (span) eng->setSpan(centre, span->lowHz, span->highHz);
            else eng->clearSpan();
            spanApplied = true; appliedCentre = centre; appliedSpan = span;
        }
        eng->setTransmitting(tx);
        eng->setColumnsPerSecond(columnsPerSecond_.load());
        state_.store(tx ? State::Transmitting : !span ? State::OutsideSegment : State::Running);

        const size_t n = pop(buf.data(), buf.size(), joins);
        if (n == 0) {
            if (!dry) dry = std::chrono::steady_clock::now();
            std::unique_lock<std::mutex> lk(mx_);
            cv_.wait_for(lk, std::chrono::milliseconds(10), [&] { return stop_; });
            continue;
        }
        if (dry && std::chrono::steady_clock::now() - *dry > kStall) joins.insert(joins.begin(), 0);
        dry.reset();
        eng->process(buf.data(), int(n), joins);
    }
}

}  // namespace lyra::dsp::skim
