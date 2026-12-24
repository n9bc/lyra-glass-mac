# No source of the Swift console build includes mainwindow.h.  Run by ctest:
#   cmake -DROOT=<repo> -DSOURCES=<a|b|...> -P scratch/mainwindow_include.cmake
#
# Since swift-only step 1a.5c the LYRA_OBSERVATORY=ON build no longer
# constructs or compiles the Qt MainWindow (CMakeLists.txt adds mainwindow.cpp,
# settingsdialog.cpp and helpcard.cpp only to the Qt UI build).  SOURCES is the
# `lyra` target's SOURCES property, `|`-separated; relative entries are under
# ROOT.  Each file is read as the console build compiles it (obs_only.cmake),
# with `//` comments stripped, and must not `#include` mainwindow.h by any
# path.  Only direct includes are checked.
#
# Non-vacuity: src/main.cpp must be in SOURCES and is scanned; mainwindow.cpp
# must not be in SOURCES.

if(NOT ROOT OR NOT SOURCES)
    message(FATAL_ERROR "pass -DROOT=<repo> -DSOURCES=<a|b|...>")
endif()
include("${CMAKE_CURRENT_LIST_DIR}/obs_only.cmake")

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
    get_filename_component(_name "${_f}" NAME)
    if(_name STREQUAL "mainwindow.cpp")
        message(SEND_ERROR "mainwindow_include: mainwindow.cpp is in the lyra sources")
        set(_fail 1)
        continue()
    endif()
    if(NOT _f MATCHES "\\.(h|hpp|cpp|mm|m)$" OR NOT EXISTS "${_f}")
        continue()
    endif()
    file(READ "${_f}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    _obs_only("${_t}" _t _err)
    if(_err)
        message(SEND_ERROR "mainwindow_include: ${_s}: ${_err}")
        set(_fail 1)
    endif()
    string(REGEX MATCH "#[ \t]*(include|import)[ \t]*[<\"]([^\">\n]*/)?mainwindow\\.h[\">]" _m "${_t}")
    if(NOT _m STREQUAL "")
        message(SEND_ERROR "mainwindow_include: ${_s} includes mainwindow.h")
        set(_fail 1)
    endif()
    math(EXPR _n "${_n} + 1")
    if(_f STREQUAL "${ROOT}/src/main.cpp")
        set(_sawMain 1)
    endif()
endforeach()
if(NOT _sawMain)
    message(SEND_ERROR "mainwindow_include: src/main.cpp was not scanned")
    set(_fail 1)
endif()
if(_fail)
    message(FATAL_ERROR "mainwindow_include: failed")
endif()
message(STATUS "mainwindow_include: ok (${_n} sources scanned)")
