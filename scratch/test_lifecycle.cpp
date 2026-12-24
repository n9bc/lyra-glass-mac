// Offline test for the engine host's ordered start/stop steps
// (src/engine/Lifecycle.h) and the quit order the host declares
// (src/engine/QuitOrder.h).  Pure: stub steps, no radio, no Qt.
//   build: cmake --build build --target test_lifecycle
//   run:   build/test_lifecycle   (or ctest -R '^lifecycle$')
#include "engine/Lifecycle.h"
#include "engine/QuitOrder.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

using lyra::engine::Lifecycle;

static int g_failures = 0;

static void check(const char *name, bool ok)
{
    std::printf("  %-66s %s\n", name, ok ? "PASS" : "FAIL");
    if (!ok) ++g_failures;
}

using Strings = std::vector<std::string>;

// A lifecycle over steps a..d whose stops append "stop <name>" to `ran` and
// whose log lines go to `log`.
struct Rig {
    Strings ran;
    Strings log;
    Lifecycle lc{{"a", "b", "c", "d"},
                 [this](const std::string &l) { log.push_back(l); }};
    Lifecycle::Action stopper(const std::string &n)
    {
        return [this, n] { ran.push_back("stop " + n); };
    }
};

int main()
{
    std::printf("test_lifecycle\n");

    {
        Rig r;
        r.lc.started("c", r.stopper("c"));
        r.lc.started("a", r.stopper("a"));
        r.lc.started("d", r.stopper("d"));
        r.lc.started("b", r.stopper("b"));
        r.lc.stop();
        check("stop runs started steps in quit order, not start order",
              r.ran == Strings{"stop a", "stop b", "stop c", "stop d"});
    }

    {
        Rig r;
        r.lc.started("a", r.stopper("a"));
        r.lc.started("c", r.stopper("c"));
        r.lc.stop();
        check("a step whose start never ran is not stopped",
              r.ran == Strings{"stop a", "stop c"});
        check("hasStarted is true only for started steps",
              r.lc.hasStarted("a") && !r.lc.hasStarted("b"));
    }

    {
        Rig r;
        r.lc.started("a", r.stopper("a"));
        r.lc.started("b", r.stopper("b"));
        r.lc.stop();
        r.lc.stop();
        check("a second stop does nothing",
              r.ran == Strings{"stop a", "stop b"});
        check("stopping() is true once stop has run", r.lc.stopping());
    }

    {
        Rig r;
        r.lc.started("b", [&r] {
            r.ran.push_back("stop b");
            r.log.push_back("(inside b)");
        });
        r.lc.started("a", r.stopper("a"));
        r.lc.stop();
        check("each stop step is logged as \"[shutdown] <step>\" before it runs",
              r.log == Strings{"[shutdown] a", "[shutdown] b", "(inside b)"});
    }

    {
        Rig r;
        r.lc.started("a", {});
        r.lc.started("b", r.stopper("b"));
        r.lc.stop();
        check("a started step with no stop action is skipped quietly",
              r.ran == Strings{"stop b"} && r.log == Strings{"[shutdown] b"});
    }

    {
        Rig r;
        bool threw = false;
        try { r.lc.started("nope", r.stopper("nope")); }
        catch (const std::invalid_argument &) { threw = true; }
        check("starting a step missing from the quit order throws", threw);
    }

    {
        Rig r;
        r.lc.started("a", r.stopper("a"));
        bool threw = false;
        try { r.lc.started("a", r.stopper("a")); }
        catch (const std::logic_error &) { threw = true; }
        check("starting the same step twice throws", threw);
    }

    {
        bool threw = false;
        try { Lifecycle bad({"a", "b", "a"}, {}); }
        catch (const std::invalid_argument &) { threw = true; }
        check("a quit order naming a step twice throws", threw);
    }

    // --- watchdog -------------------------------------------------------
    {
        Rig r;
        auto fired = std::make_shared<std::atomic<int>>(0);
        r.lc.setWatchdog({std::chrono::milliseconds(50), "armed", "fired",
                          [fired] { fired->fetch_add(1); }});
        r.lc.started("a", r.stopper("a"));
        r.lc.stop();
        check("stop arms the watchdog first, before any stop step",
              !r.log.empty() && r.log.front() == "armed"
                  && r.log.size() > 1 && r.log[1] == "[shutdown] a");
        for (int i = 0; i < 100 && fired->load() == 0; ++i)
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        check("the watchdog fires when teardown never completes",
              fired->load() == 1);
    }

    {
        auto fired = std::make_shared<std::atomic<int>>(0);
        auto log = std::make_shared<Strings>();
        {
            Lifecycle lc({"a"}, [log](const std::string &l) { log->push_back(l); });
            lc.setWatchdog({std::chrono::milliseconds(80), "armed", "fired",
                            [fired] { fired->fetch_add(1); }});
            lc.stop();
            lc.markTeardownComplete();
        }   // the Lifecycle may be gone before the watchdog wakes
        std::this_thread::sleep_for(std::chrono::milliseconds(250));
        check("the watchdog stays quiet once teardown completes",
              fired->load() == 0
                  && std::find(log->begin(), log->end(), "fired") == log->end());
    }

    // --- the engine host's declared quit order --------------------------
    {
        const auto &q = lyra::engine::kQuitOrder;
        auto at = [](const char *n) {
            return std::find(lyra::engine::kQuitOrder.begin(), lyra::engine::kQuitOrder.end(), std::string_view(n)) - lyra::engine::kQuitOrder.begin();
        };
        // The required order, from the reasons each step depends on:
        // - host services and the TX callbacks go while the stream is open;
        // - the stream closes (joins the EP6 thread) before the mic source's
        //   sink is cleared and before the cm pumps and router are freed;
        // - destroy_cmaster stops the cm threads before destroy_xmtr frees
        //   pcm->xmtr (xcmaster runs on them);
        // - the WDSP engine shuts its channels and mixer after the xmtr (the
        //   cm thread mixes TX monitor audio into that mixer);
        // - PortAudio goes last (the speaker stream uses it).
        const Strings want = {"host-services", "stream", "mic-source",
                              "cmaster", "xmtr", "wdsp-engine", "pc-audio"};
        Strings got(q.begin(), q.end());
        check("the engine host's quit order is the required order",
              got == want);
        check("host services stop before the stream closes",
              at("host-services") < at("stream"));
        check("the stream closes before the mic source and cmaster go",
              at("stream") < at("mic-source") && at("stream") < at("cmaster"));
        check("cmaster stops before the xmtr is destroyed",
              at("cmaster") < at("xmtr"));
        check("the xmtr goes before the WDSP engine shuts down",
              at("xmtr") < at("wdsp-engine"));
        check("PortAudio terminates last",
              at("pc-audio") == static_cast<long>(q.size()) - 1);

        Lifecycle lc(Strings(q.begin(), q.end()), {});
        check("a Lifecycle accepts the declared quit order", !lc.stopping());
    }

    std::printf("%s (%d failure%s)\n", g_failures ? "FAILED" : "ok",
                g_failures, g_failures == 1 ? "" : "s");
    return g_failures ? 1 : 0;
}
