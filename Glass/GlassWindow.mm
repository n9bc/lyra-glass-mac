// Lyra Glass: the window entry points main.cpp calls (see bridge/ObservatoryWindow.h), for the glass cards.

#import <AppKit/AppKit.h>

#import "bridge/LyraEngineFacade.h"
#import "bridge/ObservatoryWindow.h"
#import "LyraGlass-Swift.h"

#include <QCoreApplication>
#include <QObject>

// Strong statics: main.cpp discards the returned objects.
static LyraEngineFacade *sFacade;
static NSWindow *sHub;

LyraEngineFacade *lyra_create_engine_facade(void *stream, void *dsp, void *meter, void *prefs,
                                            void *discovery, void *profiles)
{
    sFacade = [LyraEngineFacade facadeWithStream:stream dsp:dsp meter:meter prefs:prefs
                                       discovery:discovery profiles:profiles];
    return sFacade;
}

NSWindow *lyra_show_observatory_window(LyraEngineFacade *facade)
{
    // LyraConsoleWindow hands key events to the shortcuts; event monitors never fire under Qt's loop.
    NSWindow *hub = [[LyraConsoleWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 1124, 666)
                  styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                             | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                             | NSWindowStyleMaskFullSizeContentView)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    hub.title = @"Lyra Glass";
    hub.titleVisibility = NSWindowTitleHidden;
    hub.titlebarAppearsTransparent = YES;
    // The cards are always dark. Their popovers take the window's look, so it must be dark on a light Mac too.
    hub.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    hub.releasedWhenClosed = NO;
    hub.contentMinSize = NSMakeSize(170, 84);
    sHub = hub;
    [GlassHost startWithFacade:facade hub:hub];
    [hub setContentSize:NSMakeSize(1124, 666)];
    [hub center];
    [GlassHost restoreFrameOf:hub name:@"LyraGlassHub"];
    [hub makeKeyAndOrderFront:nil];
    return hub;
}

void lyra_set_observatory_host(void *engineHost)
{
    [sFacade attachEngineHost:engineHost];
    // As in ObservatoryWindow.mm: let go of the engine before it is destroyed after app.exec().
    if (QCoreApplication *app = QCoreApplication::instance()) {
        QObject::connect(app, &QCoreApplication::aboutToQuit, app, []() { [sFacade invalidate]; });
    }
}

void lyra_raise_observatory_window(void)
{
    [sHub makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

int lyra_observatory_begin_setup(char *(*status)(void))
{
    if (!NSApp) return 0;
    [FirstRunSetupSheet presentOn:sHub status:^NSString *_Nullable {
        const char *line = status ? status() : nullptr;
        return line ? [[NSString alloc] initWithCString:line encoding:NSISOLatin1StringEncoding] : nil;
    }];
    return 1;
}

void lyra_observatory_end_setup(void)
{
    [FirstRunSetupSheet dismiss];
}
