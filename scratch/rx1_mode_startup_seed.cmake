# RX1 mode startup seed.  Run by ctest:
#   cmake -DSRC=<repo>/src -P scratch/rx1_mode_startup_seed.cmake
#
# The hybrid console build never shows the Qt MainWindow, so the QML
# Binding that pushed Prefs.mode into WdspEngine never runs.  The saved RX1
# mode must therefore be primed BEFORE openRx1(), next to the RX2 priming,
# or RX1 and the TX seed start in the engine's default USB.  Since ticket 07
# that code is EngineHost::startRadioLayer, in
# engine/EngineHostRadioLayer.cpp (it was main.cpp's deferred start).
# Guards (same body-scan idiom as oc_swl_seed_paths.cmake):
# 1. `wdspEngine->openRx1();` occurs exactly once as a statement.
# 2. Between the statement `wdspEngine->setModeRx2(prefs->modeRx2());` and
#    that openRx1 statement there is `wdspEngine->setMode(prefs->mode());`.
#    The later backup lambda (after openRx1) must not satisfy this.
# `//` line comments are stripped first, so a commented-out prime fails.
# (`/* */` comments and `#if 0` blocks are not modelled; the anchors are
# plain statements.)

if(NOT SRC)
    message(FATAL_ERROR "pass -DSRC=<repo>/src")
endif()

set(_fail 0)

file(READ "${SRC}/engine/EngineHostRadioLayer.cpp" M)
string(REPLACE "\r" "" M "${M}")
string(REGEX REPLACE "//[^\n]*" "" M "${M}")

# 1. Count the statement form only (the `;` would split a CMake list, so
#    tag each statement first and count the tags).
string(REGEX REPLACE "wdspEngine->openRx1\\(\\);" "@OPENRX1@" _tagged "${M}")
string(REGEX MATCHALL "@OPENRX1@" _calls "${_tagged}")
list(LENGTH _calls _ncalls)
if(NOT _ncalls EQUAL 1)
    message(SEND_ERROR "rx1_mode_startup_seed: expected exactly one `wdspEngine->openRx1();` statement in engine/EngineHostRadioLayer.cpp, found ${_ncalls}")
    set(_fail 1)
endif()

# 2. Region between the RX2 priming anchor and openRx1.
set(_open "wdspEngine->openRx1();")
set(_rx2  "wdspEngine->setModeRx2(prefs->modeRx2());")
set(_rx1  "wdspEngine->setMode(prefs->mode());")
string(FIND "${M}" "${_open}" _openPos)
if(_openPos EQUAL -1)
    message(SEND_ERROR "rx1_mode_startup_seed: anchor `${_open}` not found")
    set(_fail 1)
else()
    string(SUBSTRING "${M}" 0 ${_openPos} _before)
    string(FIND "${_before}" "${_rx2}" _rx2Pos REVERSE)
    if(_rx2Pos EQUAL -1)
        message(SEND_ERROR "rx1_mode_startup_seed: anchor `${_rx2}` not found before openRx1()")
        set(_fail 1)
    else()
        math(EXPR _from "${_rx2Pos} + 1")
        string(SUBSTRING "${_before}" ${_from} -1 _region)
        string(FIND "${_region}" "${_rx1}" _hit)
        if(_hit EQUAL -1)
            message(SEND_ERROR "rx1_mode_startup_seed: `${_rx1}` must appear between `${_rx2}` and `${_open}` (RX1 mode not primed before the channel opens)")
            set(_fail 1)
        endif()
    endif()
endif()

if(_fail)
    message(FATAL_ERROR "rx1_mode_startup_seed: FAILED")
endif()
message(STATUS "rx1_mode_startup_seed: ok")
