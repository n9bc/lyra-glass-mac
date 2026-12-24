// Lyra — Observatory window host.  See ObservatoryWindow.h.

#import <AppKit/AppKit.h>

#import "bridge/LyraEngineFacade.h"
#import "bridge/ObservatoryWindow.h"
#import "Observatory-Swift.h"

#include <QCoreApplication>
#include <QObject>

// Strong statics: the C++ caller discards the returned objects, so under ARC
// nothing else would keep them alive past the next autorelease pool drain.
// There is only ever one Observatory window / facade per process.
static LyraEngineFacade *sFacade;
static NSWindow *sObservatoryWindow;

LyraEngineFacade *lyra_create_engine_facade(void *stream, void *dsp,
                                            void *meter, void *prefs,
                                            void *discovery, void *profiles)
{
    sFacade = [LyraEngineFacade facadeWithStream:stream
                                             dsp:dsp
                                           meter:meter
                                           prefs:prefs
                                       discovery:discovery
                                        profiles:profiles];
    return sFacade;
}

NSWindow *lyra_show_observatory_window(LyraEngineFacade *facade)
{
    NSWindow *window = [[LyraConsoleWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 1200, 800)
                  styleMask:(NSWindowStyleMaskTitled
                             | NSWindowStyleMaskClosable
                             | NSWindowStyleMaskMiniaturizable
                             | NSWindowStyleMaskResizable)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.title = @"Lyra Mac Edition";
    window.releasedWhenClosed = NO;

    // The console installs its own menus, Settings… ⌘, included
    // (ConsoleShell.installMenus), and re-installs them after Qt rebuilds the
    // menu bar.
    NSView *hostingView = [ObservatoryHost createHostingViewWithFacade:facade];
    window.contentView = hostingView;

    sObservatoryWindow = window;
    [window center];
    [window makeKeyAndOrderFront:nil];
    return window;
}

void lyra_set_observatory_host(void *engineHost)
{
    [sFacade attachEngineHost:engineHost];

    // Drop the facade's Qt connections and engine pointers before the engine
    // objects are destroyed after app.exec() returns.  Order-independent among
    // the aboutToQuit handlers: -invalidate only disconnects and forgets, and
    // the engine objects all still exist while aboutToQuit runs.  (Connected
    // after main.cpp's teardown handlers, so in practice it runs after their
    // stream close; if it ran first, that close would just notify no one.)
    if (QCoreApplication *app = QCoreApplication::instance()) {
        QObject::connect(app, &QCoreApplication::aboutToQuit, app,
                         []() { [sFacade invalidate]; });
    }
}

void lyra_raise_observatory_window(void)
{
    if (sObservatoryWindow) {
        [sObservatoryWindow makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    }
}

int lyra_observatory_begin_setup(char *(*status)(void))
{
    if (!NSApp) return 0;
    [FirstRunSetupSheet presentOn:sObservatoryWindow
                           status:^NSString *_Nullable {
        if (!status) return nil;
        const char *line = status();
        // WDSP's status buffer is plain ASCII; Latin-1 never fails to decode.
        return line ? [[NSString alloc] initWithCString:line
                                               encoding:NSISOLatin1StringEncoding]
                    : nil;
    }];
    return 1;
}

void lyra_observatory_end_setup(void)
{
    [FirstRunSetupSheet dismiss];
}
