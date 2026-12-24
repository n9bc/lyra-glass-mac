# CMakeLists.txt brings in no Qt UI module (swift-only Phase 4), and none of
# the modules the Qt-free engine work has already removed.  Run by ctest:
#   cmake -DROOT=<repo> -P scratch/no_qt_ui_modules.cmake
#
# The UI is the SwiftUI console; the engine keeps Qt Core and Gui until
# .scratch/qt-free-engine takes them out.
# SerialPort went with CAT and serial keying (2026-12-06); Multimedia went
# when audio output and voice-keyer Review moved to PortAudio (2026-12-06);
# Network and WebSockets went when sockets moved to src/net (2026-12-06).  With the banned
# modules absent from find_package, their headers are not on any
# include path, so a source that reaches for one fails to compile.  This scan
# guards that line itself: the find_package(Qt6 ...) COMPONENTS list and every
# Qt6::<Module> link must name none of those modules.  `#` comments are
# stripped first.

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()
file(READ "${ROOT}/CMakeLists.txt" _t)
string(REPLACE "\r" "" _t "${_t}")
string(REGEX REPLACE "#[^\n]*" "" _t "${_t}")

set(_banned Widgets Quick QuickWidgets QuickControls2 Qml ShaderTools OpenGLWidgets
            SerialPort Multimedia Network WebSockets)
set(_fail 0)

string(REGEX MATCH "find_package\\(Qt6[^)]*\\)" _fp "${_t}")
if(_fp STREQUAL "")
    message(FATAL_ERROR "no_qt_ui_modules: no find_package(Qt6 ...) found (scan is vacuous)")
endif()
string(REGEX REPLACE "[ \t\n]+" ";" _words "${_fp}")
foreach(_m IN LISTS _banned)
    if("${_m}" IN_LIST _words OR "${_m})" IN_LIST _words)
        message(SEND_ERROR "no_qt_ui_modules: find_package(Qt6) asks for ${_m}")
        set(_fail 1)
    endif()
    string(REGEX MATCH "Qt6::${_m}([^A-Za-z0-9]|$)" _l "${_t}")
    if(NOT _l STREQUAL "")
        message(SEND_ERROR "no_qt_ui_modules: CMakeLists.txt links Qt6::${_m}")
        set(_fail 1)
    endif()
endforeach()
if(_fail)
    message(FATAL_ERROR "no_qt_ui_modules: FAILED")
endif()
message(STATUS "no_qt_ui_modules: ${_fp}")
