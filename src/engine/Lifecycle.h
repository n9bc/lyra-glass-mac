// Lyra — Lifecycle: the engine host's named start and stop steps.
//
// The engine host declares its quit order (engine/QuitOrder.h) once.  As each
// start step runs it records the step and the action that undoes it; stop()
// then runs the recorded stop actions in the declared quit order, which is
// explicit and not the reverse of start.  A step whose start never ran (WDSP
// failed to load, or Lyra quit before the radio layer came up) is skipped.
// stop() is idempotent.  It logs "[shutdown] <step>" before each stop step,
// so a hang shows where teardown stopped.
//
// The watchdog (Task #40) is armed first by stop(): if teardown has not been
// marked complete within its timeout, it logs its fired line and calls its
// timeout action (by default std::_Exit(1)).  The watchdog thread is detached
// and keeps only shared state, so it may outlive the Lifecycle.
//
// Plain C++ (no Qt), so ticket 06 can keep it as is.  Main thread only,
// except the watchdog thread.

#pragma once

#include <atomic>
#include <chrono>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace lyra::engine {

class Lifecycle {
public:
    using Action = std::function<void()>;
    using Logger = std::function<void(const std::string &)>;

    struct Watchdog {
        std::chrono::milliseconds timeout{10000};
        std::string armedLine;   // logged when stop() arms it
        std::string firedLine;   // logged when it fires
        Action onTimeout;        // empty: std::_Exit(1)
    };

    // quitOrder: every step name, in the order stop() runs them.  Throws
    // std::invalid_argument if a name appears twice.  log may be empty.
    Lifecycle(std::vector<std::string> quitOrder, Logger log);

    // Records that `step` has started and that `stop` undoes it (an empty
    // stop is allowed: nothing to undo).  Throws std::invalid_argument for a
    // name missing from the quit order and std::logic_error for a step
    // already started.
    void started(const std::string &step, Action stop);
    bool hasStarted(const std::string &step) const;

    void setWatchdog(Watchdog w);

    // Arms the watchdog (if set), then runs the stop of each started step in
    // quit order.  A second call does nothing.
    void stop();
    bool stopping() const { return stopping_; }

    // Teardown finished: the watchdog will not fire.
    void markTeardownComplete();

private:
    struct Step {
        std::string name;
        bool started = false;
        Action stop;
    };
    Step *find(const std::string &name);
    const Step *find(const std::string &name) const;
    void log(const std::string &line) const;

    std::vector<Step> steps_;
    Logger log_;
    bool stopping_ = false;
    bool haveWatchdog_ = false;
    Watchdog watchdog_;
    std::shared_ptr<std::atomic<bool>> complete_ =
        std::make_shared<std::atomic<bool>>(false);
};

} // namespace lyra::engine
