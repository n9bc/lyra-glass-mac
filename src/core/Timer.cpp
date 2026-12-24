// Lyra — lyra::core::Timer on QTimer (ticket 04).  See core/Timer.h.
#include "core/Timer.h"

#include <QObject>
#include <QTimer>

namespace lyra::core {

struct Timer::Impl {
    QTimer *timer = nullptr;   // lives on the creating thread
    Callback cb;
    bool firing = false;       // inside cb right now
};

Timer::Timer() : d_(std::make_unique<Impl>())
{
    d_->timer = new QTimer();
    Impl *d = d_.get();
    QObject::connect(d->timer, &QTimer::timeout, [d]() {
        // Run a copy: the callback may destroy this Timer (and so `d` and
        // d->cb).  After cb() returns nothing here touches `d` unless the
        // Timer is still alive, which its destructor signals by clearing
        // the connection below.
        Callback cb = d->cb;
        d->firing = true;
        if (cb)
            cb();
    });
    // Runs after the slot above (connect order), only while the Timer lives:
    // the destructor disconnects it first.
    QObject::connect(d->timer, &QTimer::timeout, d->timer, [d]() {
        d->firing = false;
    });
}

Timer::~Timer()
{
    QTimer *t = d_->timer;
    t->stop();
    QObject::disconnect(t, nullptr, nullptr, nullptr);
    // A QTimer must not be deleted inside its own timeout emission.
    if (d_->firing)
        t->deleteLater();
    else
        delete t;
}

void Timer::setCallback(Callback cb) { d_->cb = std::move(cb); }

void Timer::start(std::chrono::milliseconds interval, Mode mode)
{
    d_->timer->setSingleShot(mode == SingleShot);
    d_->timer->start(interval);   // restarts if active
}

void Timer::stop() { d_->timer->stop(); }

bool Timer::isActive() const { return d_->timer->isActive(); }

std::chrono::milliseconds Timer::interval() const
{
    return d_->timer->intervalAsDuration();
}

void Timer::singleShot(std::chrono::milliseconds delay, Callback cb)
{
    // No context object: Qt fires it on the calling thread.
    QTimer::singleShot(delay, std::move(cb));
}

} // namespace lyra::core
