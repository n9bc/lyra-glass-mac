// Lyra — C-linkage entry points main.cpp uses to start the SwiftUI
// Observatory UI instead of the Qt MainWindow (LYRA_OBSERVATORY builds).
//
// Plain C declarations only, so the header is includable from C++ (main.cpp)
// and Obj-C++ alike.  Pointers are passed as void* for the same reason the
// facade factory takes them.

#pragma once

#ifdef __OBJC__
#import <Foundation/Foundation.h>
@class LyraEngineFacade;
@class NSWindow;
#endif

#ifdef __cplusplus
extern "C" {
#endif

#ifdef __OBJC__
/// Creates the Obj-C++ facade from raw C++ pointers (HL2Stream*, WdspEngine*,
/// MeterModel*, Prefs*, HL2Discovery*, ProfileManager*).  The facade does not
/// own them.
LyraEngineFacade * _Nonnull lyra_create_engine_facade(
    void * _Nonnull stream,
    void * _Nonnull dsp,
    void * _Nonnull meter,
    void * _Nonnull prefs,
    void * _Nonnull discovery,
    void * _Nonnull profiles);

/// Creates, shows and returns (retained) the Observatory NSWindow.
NSWindow * _Nonnull lyra_show_observatory_window(
    LyraEngineFacade * _Nonnull facade);

/// Attaches the EngineHost to the facade (-attachEngineHost:).
void lyra_set_observatory_host(void * _Nonnull engineHost);

/// Raises and focuses the Observatory window (e.g. for single-instance).
void lyra_raise_observatory_window(void);

#else
// C++ callers see opaque pointers.
void *lyra_create_engine_facade(void *stream, void *dsp, void *meter,
                                void *prefs, void *discovery, void *profiles);
void *lyra_show_observatory_window(void *facade);
void lyra_set_observatory_host(void *engineHost);
void lyra_raise_observatory_window(void);
#endif

/// Puts the one-time FFT setup notice up as a sheet on the Observatory window
/// (or a centred window if it is not shown).  `status` returns WDSP's live
/// "Planning … FFT size N" line and may be null.  Returns nonzero when the
/// notice is up; zero means the caller should show its own.
int lyra_observatory_begin_setup(char *(*status)(void));

/// Takes the setup notice down.  Safe when it is not up.
void lyra_observatory_end_setup(void);

#ifdef __cplusplus
}
#endif
