# No source the lyra target compiles includes a Qt Gui header, except
# <QGuiApplication> in src/main.cpp (qt-free-engine ticket 02).  Run by ctest:
#   cmake -DROOT=<repo> -DSOURCES=<a|b|...> -DGUI_HEADERS=<QtGui include dir>
#         -P scratch/no_qt_gui_headers.cmake
#
# The banned names are read from Qt Gui's own include directory (every
# extension-less "Q*" class header there, e.g. QColor, QPainter), so the
# list can't go stale.  Each .h/.hpp/.cpp/.mm/.m in SOURCES is read with `//`
# comments stripped; it must not include <QtGui>, <QtGui/...> or <Q...> for
# any of those names.  QGuiApplication stays until ticket 06 hands the event
# loop to NSApplication.
#
# Non-vacuity: GUI_HEADERS must hold QColor and QGuiApplication, and
# src/main.cpp must be in SOURCES and scanned.

if(NOT ROOT OR NOT SOURCES OR NOT GUI_HEADERS)
    message(FATAL_ERROR "pass -DROOT=<repo> -DSOURCES=<a|b|...> -DGUI_HEADERS=<dir>")
endif()

file(GLOB _hdrs RELATIVE "${GUI_HEADERS}" "${GUI_HEADERS}/Q*")
set(_banned "")
foreach(_h IN LISTS _hdrs)
    if(NOT _h MATCHES "\\." AND NOT IS_DIRECTORY "${GUI_HEADERS}/${_h}")
        list(APPEND _banned "${_h}")
    endif()
endforeach()
if(NOT "QColor" IN_LIST _banned OR NOT "QGuiApplication" IN_LIST _banned)
    message(FATAL_ERROR "no_qt_gui_headers: ${GUI_HEADERS} is not Qt Gui's include dir (scan is vacuous)")
endif()

string(REPLACE "|" ";" _srcs "${SOURCES}")
set(_fail 0)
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
    get_filename_component(_name "${_f}" NAME)
    file(READ "${_f}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    string(REGEX MATCHALL "#[ \t]*(include|import)[ \t]*<[^>\n]+>" _incs "${_t}")
    foreach(_inc IN LISTS _incs)
        string(REGEX REPLACE "^#[ \t]*(include|import)[ \t]*<([^>]+)>$" "\\2" _hdr "${_inc}")
        set(_bad 0)
        if(_hdr STREQUAL "QtGui" OR _hdr MATCHES "^QtGui/")
            set(_bad 1)
        elseif("${_hdr}" IN_LIST _banned)
            set(_bad 1)
            if(_hdr STREQUAL "QGuiApplication" AND _name STREQUAL "main.cpp")
                set(_bad 0)
            endif()
        endif()
        if(_bad)
            message(SEND_ERROR "no_qt_gui_headers: ${_s}: <${_hdr}>")
            set(_fail 1)
        endif()
    endforeach()
    if(_name STREQUAL "main.cpp")
        set(_sawMain 1)
    endif()
endforeach()

if(NOT _sawMain)
    message(SEND_ERROR "no_qt_gui_headers: src/main.cpp was not in SOURCES (scan is vacuous)")
    set(_fail 1)
endif()
if(_fail)
    message(FATAL_ERROR "no_qt_gui_headers: failed")
endif()
list(LENGTH _banned _nb)
message(STATUS "no_qt_gui_headers: ok (${_nb} Qt Gui headers banned)")
