# No source the lyra target compiles includes a Qt Quick or QML header
# (swift-only step 1b: the UI is the SwiftUI console).  Run by ctest:
#   cmake -DROOT=<repo> -DSOURCES=<a|b|...> -P scratch/no_qt_quick.cmake
#
# SOURCES is the `lyra` target's SOURCES property, `|`-separated; relative
# entries are under ROOT.  Each .h/.hpp/.cpp/.mm/.m file is read with `//`
# comments stripped and must not `#include` or `#import` a header from QtQuick,
# QtQml, QtQuickWidgets or QtQuickControls2, nor one named QQuick*, QQml* or
# QJS*.  Only direct includes are checked.
#
# Non-vacuity: src/main.cpp must be in SOURCES and is scanned.

if(NOT ROOT OR NOT SOURCES)
    message(FATAL_ERROR "pass -DROOT=<repo> -DSOURCES=<a|b|...>")
endif()

string(REPLACE "|" ";" _srcs "${SOURCES}")
set(_fail 0)
set(_n 0)
set(_sawMain 0)
foreach(_s IN LISTS _srcs)
    if(IS_ABSOLUTE "${_s}")
        set(_f "${_s}")
    else()
        set(_f "${ROOT}/${_s}")
    endif()
    if(NOT _f MATCHES "\\.(h|hpp|cpp|mm|m)$" OR NOT EXISTS "${_f}")
        continue()
    endif()
    file(READ "${_f}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    string(REGEX MATCH "#[ \t]*(include|import)[ \t]*[<\"](QtQuick|QtQml|QtQuickWidgets|QtQuickControls2)(/[^\">\n]*)?[\">]" _m1 "${_t}")
    string(REGEX MATCH "#[ \t]*(include|import)[ \t]*[<\"](QQuick|QQml|QJS)[A-Za-z]*[\">]" _m2 "${_t}")
    if(NOT _m1 STREQUAL "" OR NOT _m2 STREQUAL "")
        message(SEND_ERROR "no_qt_quick: ${_s}: ${_m1}${_m2}")
        set(_fail 1)
    endif()
    math(EXPR _n "${_n} + 1")
    get_filename_component(_name "${_f}" NAME)
    if(_name STREQUAL "main.cpp")
        set(_sawMain 1)
    endif()
endforeach()

if(NOT _sawMain)
    message(SEND_ERROR "no_qt_quick: src/main.cpp was not in SOURCES (scan is vacuous)")
    set(_fail 1)
endif()
if(_fail)
    message(FATAL_ERROR "no_qt_quick: FAILED")
endif()
message(STATUS "no_qt_quick: ${_n} sources scanned, none includes Qt Quick or QML")
