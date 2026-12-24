// Offline test for lyra::core::Timer (src/core/Timer.h): single-shot and
// repeating firing, stop, restart, cancel on destroy, stop from inside the
// callback, and thread affinity (a timer fires on the thread that made it).
// The Timer is Qt-backed for now (ticket 04), so the test turns a Qt event
// loop; the assertions only use the Timer's own interface.
//   build: cmake --build build --target test_core_timer
//   run:   build/test_core_timer   (or ctest -R '^core_timer$')
#include "core/Timer.h"

#include <QCoreApplication>
#include <QElapsedTimer>
#include <QEventLoop>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <memory>
#include <thread>

using lyra::core::Timer;
using namespace std::chrono_literals;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-66s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

// Turn this thread's event loop for `ms`.
static void spin(std::chrono::milliseconds ms)
{
    QElapsedTimer t;
    t.start();
    while (t.elapsed() < ms.count())
        QCoreApplication::processEvents(QEventLoop::AllEvents, 5);
}

static void singleShotFiresOnceAfterItsInterval()
{
    int fired = 0;
    Timer t;
    t.setCallback([&] { ++fired; });
    t.start(40ms);
    check("single-shot: active once started", t.isActive());
    spin(10ms);
    check("single-shot: not fired before its interval", fired == 0);
    spin(120ms);
    check("single-shot: fired exactly once", fired == 1);
    check("single-shot: inactive after firing", !t.isActive());
}

static void repeatingFiresUntilStopped()
{
    int fired = 0;
    Timer t;
    t.setCallback([&] { ++fired; });
    t.start(10ms, Timer::Repeating);
    spin(120ms);
    check("repeating: fired several times", fired >= 3);
    check("repeating: still active", t.isActive());
    t.stop();
    const int atStop = fired;
    spin(60ms);
    check("repeating: no firing after stop", fired == atStop);
    check("repeating: inactive after stop", !t.isActive());
}

static void stopBeforeFiringCancels()
{
    int fired = 0;
    Timer t;
    t.setCallback([&] { ++fired; });
    t.start(20ms);
    t.stop();
    spin(80ms);
    check("stop before firing: never fires", fired == 0);
}

static void destroyingAnActiveTimerCancelsIt()
{
    int fired = 0;
    {
        Timer t;
        t.setCallback([&] { ++fired; });
        t.start(20ms);
    }
    spin(80ms);
    check("destroy while active: never fires", fired == 0);
}

static void startWhileActiveRestarts()
{
    int fired = 0;
    Timer t;
    t.setCallback([&] { ++fired; });
    t.start(30ms);
    spin(15ms);
    t.start(60ms);           // restart: the first deadline is gone
    spin(30ms);              // 45 ms after the first start
    check("restart: the first deadline does not fire", fired == 0);
    spin(100ms);
    check("restart: fires once at the new deadline", fired == 1);
    check("restart: reports its interval", t.interval() == 60ms);
}

static void stopFromInsideTheCallback()
{
    int fired = 0;
    Timer t;
    t.setCallback([&] { if (++fired == 2) t.stop(); });
    t.start(10ms, Timer::Repeating);
    spin(120ms);
    check("stop inside callback: fired exactly twice", fired == 2);
}

static void destroyFromInsideTheCallback()
{
    int fired = 0;
    auto t = std::make_unique<Timer>();
    t->setCallback([&] { ++fired; t.reset(); });
    t->start(10ms, Timer::Repeating);
    spin(80ms);
    check("destroy inside callback: fired once, no crash", fired == 1 && !t);
}

static void staticSingleShotFiresOnce()
{
    int fired = 0;
    Timer::singleShot(20ms, [&] { ++fired; });
    spin(100ms);
    check("static singleShot: fired exactly once", fired == 1);
}

// A timer made on a worker thread fires on that worker thread, both the
// object form and the static single-shot.
static void firesOnTheThreadThatMadeIt()
{
    std::atomic<bool> objOnWorker{false}, shotOnWorker{false};
    std::atomic<int> objFired{0}, shotFired{0};
    std::thread worker([&] {
        // The worker's event loop first: on a plain std::thread Qt makes the
        // thread's event dispatcher when its first QEventLoop is built.
        QEventLoop loop;
        const auto me = std::this_thread::get_id();
        Timer t;
        t.setCallback([&] {
            objOnWorker = (std::this_thread::get_id() == me);
            ++objFired;
        });
        t.start(10ms);
        Timer::singleShot(10ms, [&] {
            shotOnWorker = (std::this_thread::get_id() == me);
            ++shotFired;
        });
        QElapsedTimer el;
        el.start();
        while (el.elapsed() < 120)
            loop.processEvents(QEventLoop::AllEvents, 5);
    });
    // The main thread's loop must not be the one that runs them.
    spin(150ms);
    worker.join();
    check("affinity: object timer fired once", objFired == 1);
    check("affinity: object timer ran on its own thread", objOnWorker);
    check("affinity: static single-shot fired once", shotFired == 1);
    check("affinity: static single-shot ran on its own thread", shotOnWorker);
}

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    std::printf("lyra::core::Timer\n");
    singleShotFiresOnceAfterItsInterval();
    repeatingFiresUntilStopped();
    stopBeforeFiringCancels();
    destroyingAnActiveTimerCancelsIt();
    startWhileActiveRestarts();
    stopFromInsideTheCallback();
    destroyFromInsideTheCallback();
    staticSingleShotFiresOnce();
    firesOnTheThreadThatMadeIt();
    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
