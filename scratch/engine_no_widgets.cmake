# src/engine and src/mcp have no Qt Widgets and no QML.  Run by ctest:
#   cmake -DROOT=<repo> -P scratch/engine_no_widgets.cmake
#
# Phase 1 moves MainWindow's services into EngineHost, which must run with no
# Qt window at all, and EngineHost builds the MCP server.  So no file under
# src/engine/ or src/mcp/ (.h, .cpp, .mm, any depth) may name QWidget*,
# QDialog*, QMessageBox*, QFileDialog*, QApplication*, QSystemTrayIcon*,
# QAction*, QMenu*, QQuick* or QQml*, or include <QtWidgets...>.  Each name is matched at the start of an identifier, so
# QGuiApplication and QCoreApplication pass.  Moved classes that still use
# Widgets inside (VoiceKeyer's file dialogs) stay where they are; only their
# construction moves.
#
# Non-vacuity: the scan passes with nothing to check only while
# src/engine/EngineHost.cpp does not exist.  Once it exists, it must be one of
# the scanned files.
#
# `//` line comments are stripped first.  (`/* */` comments and string
# literals are not modelled: a banned name in either fails, which is safe.)

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()

set(_fail 0)
file(GLOB_RECURSE _files LIST_DIRECTORIES false
     "${ROOT}/src/engine/*.h" "${ROOT}/src/engine/*.cpp" "${ROOT}/src/engine/*.mm"
     "${ROOT}/src/mcp/*.h" "${ROOT}/src/mcp/*.cpp" "${ROOT}/src/mcp/*.mm")
list(SORT _files)

set(_host "${ROOT}/src/engine/EngineHost.cpp")
if(EXISTS "${_host}" AND NOT _host IN_LIST _files)
    message(SEND_ERROR "engine_no_widgets: ${_host} exists but was not scanned")
    set(_fail 1)
endif()

set(_banned QWidget QDialog QMessageBox QFileDialog QApplication
            QSystemTrayIcon QAction QMenu QQuick QQml)
foreach(_f IN LISTS _files)
    file(READ "${_f}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    file(RELATIVE_PATH _rel "${ROOT}" "${_f}")
    foreach(_b IN LISTS _banned)
        string(REGEX MATCH "(^|[^A-Za-z0-9_])${_b}" _m "\n${_t}")
        if(NOT _m STREQUAL "")
            message(SEND_ERROR "engine_no_widgets: ${_rel} names `${_b}` (no Qt Widgets or QML in src/engine or src/mcp)")
            set(_fail 1)
        endif()
    endforeach()
    string(REGEX MATCH "#[ \t]*include[ \t]*<QtWidgets" _m "${_t}")
    if(NOT _m STREQUAL "")
        message(SEND_ERROR "engine_no_widgets: ${_rel} includes <QtWidgets...>")
        set(_fail 1)
    endif()
endforeach()

if(_fail)
    message(FATAL_ERROR "engine_no_widgets: failed")
endif()
list(LENGTH _files _n)
if(EXISTS "${_host}")
    message(STATUS "engine_no_widgets: ok (${_n} files, EngineHost.cpp among them)")
else()
    message(STATUS "engine_no_widgets: ok (${_n} files, no EngineHost.cpp yet)")
endif()
