// Lyra — lyra::core::Timer: a single-shot or repeating timer that fires on
// the thread that created it (ticket 04, qt-free-engine).  The interface is
// Qt-free; the implementation is QTimer for now and moves to the main
// CFRunLoop / dispatch in ticket 06.  The creating thread must run an event
// loop (the Qt one today).  Thread-affine: create, start, stop and destroy a
// Timer on one thread.  Destroying an active timer cancels it, also from
// inside its own callback.
#pragma once

#include <chrono>
#include <functional>
#include <memory>

namespace lyra::core {

class Timer {
public:
    using Callback = std::function<void()>;
    enum Mode { SingleShot, Repeating };

    Timer();
    ~Timer();
    Timer(const Timer &) = delete;
    Timer &operator=(const Timer &) = delete;

    // What runs on each firing.  Set it before start().
    void setCallback(Callback cb);

    // Arms the timer; restarts it (a fresh deadline) if it is already active.
    void start(std::chrono::milliseconds interval, Mode mode = SingleShot);
    void stop();

    bool isActive() const;
    std::chrono::milliseconds interval() const;

    // Fires `cb` once after `delay` on the calling thread.  Cannot be
    // cancelled; use a Timer object for that.
    static void singleShot(std::chrono::milliseconds delay, Callback cb);

private:
    struct Impl;
    std::unique_ptr<Impl> d_;
};

} // namespace lyra::core
