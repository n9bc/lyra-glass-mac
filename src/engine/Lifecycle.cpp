// Lyra — Lifecycle: the engine host's named start and stop steps.  See the
// header.

#include "engine/Lifecycle.h"

#include <cstdlib>
#include <stdexcept>
#include <thread>
#include <utility>

namespace lyra::engine {

Lifecycle::Lifecycle(std::vector<std::string> quitOrder, Logger log)
    : log_(std::move(log))
{
    for (auto &n : quitOrder) {
        if (find(n))
            throw std::invalid_argument("Lifecycle: step named twice: " + n);
        steps_.push_back(Step{std::move(n), false, {}});
    }
}

Lifecycle::Step *Lifecycle::find(const std::string &name)
{
    for (auto &s : steps_)
        if (s.name == name) return &s;
    return nullptr;
}

const Lifecycle::Step *Lifecycle::find(const std::string &name) const
{
    for (const auto &s : steps_)
        if (s.name == name) return &s;
    return nullptr;
}

void Lifecycle::log(const std::string &line) const
{
    if (log_) log_(line);
}

void Lifecycle::started(const std::string &step, Action stop)
{
    Step *s = find(step);
    if (!s)
        throw std::invalid_argument("Lifecycle: step not in the quit order: " + step);
    if (s->started)
        throw std::logic_error("Lifecycle: step started twice: " + step);
    s->started = true;
    s->stop = std::move(stop);
}

bool Lifecycle::hasStarted(const std::string &step) const
{
    const Step *s = find(step);
    return s && s->started;
}

void Lifecycle::setWatchdog(Watchdog w)
{
    watchdog_ = std::move(w);
    haveWatchdog_ = true;
}

void Lifecycle::stop()
{
    if (stopping_) return;
    stopping_ = true;

    if (haveWatchdog_) {
        log(watchdog_.armedLine);
        // The thread keeps copies only: the Lifecycle may be gone when it
        // wakes.
        std::thread([complete = complete_, timeout = watchdog_.timeout,
                     fired = watchdog_.firedLine, onTimeout = watchdog_.onTimeout,
                     logger = log_]() {
            std::this_thread::sleep_for(timeout);
            if (complete->load(std::memory_order_acquire)) return;
            if (logger) logger(fired);
            if (onTimeout)
                onTimeout();
            else
                std::_Exit(1);
        }).detach();
    }

    for (auto &s : steps_) {
        if (!s.started || !s.stop) continue;
        log("[shutdown] " + s.name);
        s.stop();
    }
}

void Lifecycle::markTeardownComplete()
{
    complete_->store(true, std::memory_order_release);
}

} // namespace lyra::engine
