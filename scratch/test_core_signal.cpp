// Offline test for lyra::core::Signal (src/core/Signal.h): slots run in
// connect order with the fired arguments; disconnect, ScopedConnection, and
// the emission edge cases Qt's direct connects already have (disconnect or
// connect from inside a slot, recursive fire, the signal destroyed by one of
// its own slots).  Pure: no Qt, no event loop.
//   build: cmake --build build --target test_core_signal
//   run:   build/test_core_signal   (or ctest -R '^core_signal$')
#include "core/Signal.h"

#include <cstdio>
#include <memory>
#include <string>
#include <utility>
#include <vector>

using lyra::core::Connection;
using lyra::core::ScopedConnection;
using lyra::core::Signal;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-66s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

using Log = std::vector<std::string>;

static void slotsRunInConnectOrderWithTheArguments()
{
    Signal<int, const std::string &> sig;
    Log log;
    sig.connect([&](int n, const std::string &s) { log.push_back("a" + std::to_string(n) + s); });
    sig.connect([&](int n, const std::string &s) { log.push_back("b" + std::to_string(n) + s); });
    sig.connect([&](int, const std::string &) { log.push_back("c"); });
    sig.fire(7, "x");
    check("order: slots run in connect order", log == Log{"a7x", "b7x", "c"});
    sig.fire(8, "y");
    check("order: every fire runs every slot", log.size() == 6 && log[3] == "a8y");

    Signal<> bare;
    int n = 0;
    bare.connect([&] { ++n; });
    bare.fire();
    check("no-argument signal fires", n == 1);
}

static void disconnectStopsTheSlot()
{
    Signal<> sig;
    int a = 0, b = 0;
    Connection ca = sig.connect([&] { ++a; });
    sig.connect([&] { ++b; });
    check("connection: connected after connect", ca.connected());
    ca.disconnect();
    sig.fire();
    check("disconnect: slot no longer runs", a == 0 && b == 1);
    check("disconnect: reports not connected", !ca.connected());
    ca.disconnect();   // twice is harmless
    check("disconnect: twice is harmless", !ca.connected());

    Connection none;
    none.disconnect();
    check("default connection: not connected, disconnect is a no-op", !none.connected());
}

static void scopedConnectionDisconnectsAtScopeEnd()
{
    Signal<> sig;
    int n = 0;
    {
        ScopedConnection sc = sig.connect([&] { ++n; });
        sig.fire();
    }
    sig.fire();
    check("scoped: runs while in scope, not after", n == 1);

    ScopedConnection outer;
    {
        ScopedConnection inner = sig.connect([&] { ++n; });
        outer = std::move(inner);   // ownership moves out of the scope
    }
    sig.fire();
    check("scoped: a moved-to holder keeps it connected", n == 2);
    outer = ScopedConnection();     // assigning over it disconnects
    sig.fire();
    check("scoped: assigning over the holder disconnects", n == 2);
}

// Qt: a slot disconnected during an emission is not called later in it.
static void disconnectInsideAnEmission()
{
    Signal<> sig;
    Log log;
    Connection later;
    sig.connect([&] { log.push_back("a"); later.disconnect(); });
    later = sig.connect([&] { log.push_back("b"); });
    sig.fire();
    check("disconnect in slot: a later slot is skipped this time", log == Log{"a"});

    Signal<> self;
    int n = 0;
    Connection me;
    me = self.connect([&] { ++n; me.disconnect(); });
    self.fire();
    self.fire();
    check("disconnect in slot: a slot can disconnect itself", n == 1);
}

// Qt: a slot connected during an emission runs from the next one on.
static void connectInsideAnEmission()
{
    Signal<> sig;
    Log log;
    bool added = false;
    sig.connect([&] {
        log.push_back("a");
        if (!added) {
            added = true;
            sig.connect([&] { log.push_back("new"); });
        }
    });
    sig.fire();
    check("connect in slot: not run in the same emission", log == Log{"a"});
    sig.fire();
    check("connect in slot: runs from the next emission", log == (Log{"a", "a", "new"}));
}

static void recursiveFire()
{
    Signal<int> sig;
    Log log;
    sig.connect([&](int depth) {
        log.push_back("a" + std::to_string(depth));
        if (depth < 2) sig.fire(depth + 1);
    });
    sig.connect([&](int depth) { log.push_back("b" + std::to_string(depth)); });
    sig.fire(0);
    check("recursive fire: nested emissions complete in order",
          log == (Log{"a0", "a1", "a2", "b2", "b1", "b0"}));
}

// The owner of a signal destroyed by one of its slots: the rest of that
// emission is skipped and nothing touches freed memory.
static void signalDestroyedByItsOwnSlot()
{
    auto sig = std::make_unique<Signal<>>();
    Log log;
    Connection c1 = sig->connect([&] { log.push_back("a"); sig.reset(); });
    Connection c2 = sig->connect([&] { log.push_back("b"); });
    sig->fire();
    check("destroyed in slot: later slots skipped, no crash", log == Log{"a"} && !sig);
    check("destroyed: its connections report not connected", !c1.connected() && !c2.connected());
    c2.disconnect();
    check("destroyed: disconnect after is a no-op", !c2.connected());
}

// Disconnecting lets go of what the slot captured (when not mid-emission).
static void disconnectReleasesTheSlot()
{
    Signal<> sig;
    auto held = std::make_shared<int>(1);
    Connection c = sig.connect([held] { (void)held; });
    check("release: slot holds its capture", held.use_count() == 2);
    c.disconnect();
    check("release: disconnect drops the capture", held.use_count() == 1);

    auto held2 = std::make_shared<int>(2);
    {
        Signal<> gone;
        gone.connect([held2] { (void)held2; });
    }
    check("release: destroying the signal drops the capture", held2.use_count() == 1);
}

int main()
{
    std::printf("lyra::core::Signal\n");
    slotsRunInConnectOrderWithTheArguments();
    disconnectStopsTheSlot();
    scopedConnectionDisconnectsAtScopeEnd();
    disconnectInsideAnEmission();
    connectInsideAnEmission();
    recursiveFire();
    signalDestroyedByItsOwnSlot();
    disconnectReleasesTheSlot();
    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "OK",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
