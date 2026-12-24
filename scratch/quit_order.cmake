# The quit path is one connection to the engine host's stop().  Run by ctest:
#   cmake -DROOT=<repo> -P scratch/quit_order.cmake
#
# EngineHost::stop() runs the declared quit order (src/engine/QuitOrder.h)
# through Lifecycle; the order itself, host services first, is checked by
# the lifecycle unit test (scratch/test_lifecycle.cpp).  This scan keeps the
# rules that a unit test cannot see:
# 1. src/main.cpp connects aboutToQuit exactly once, and that connection
#    names `&lyra::engine::EngineHost::stop`, so no stop step hangs off
#    connect order again;
# 2. in src/engine/EngineHost.cpp the host-services step (from
#    `started("host-services"` to the end of its lambda, the next `});`)
#    calls `shutdownServices(` before `registerTxIqSource(`: the services
#    stop while the stream and its TX callbacks are still live;
# 3. no file under src/engine/ connects to `aboutToQuit`: the host stops its
#    services only through stop(), so the order lives in one place.
#
# Rules 1 and 3 match the signal as `::aboutToQuit` (any connect names it
# that way), so the watchdog's log text "aboutToQuit FIRED" does not count.
# `//` line comments are stripped first.

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()

set(_fail 0)
function(_err text)
    message(SEND_ERROR "quit_order: ${text}")
    set(_fail 1 PARENT_SCOPE)
endfunction()

function(_read path out)
    file(READ "${path}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    set(${out} "${_t}" PARENT_SCOPE)
endfunction()

# --- 1 ---------------------------------------------------------------------
_read("${ROOT}/src/main.cpp" M)
string(REGEX MATCHALL "::aboutToQuit" _hits "${M}")
list(LENGTH _hits _n)
if(NOT _n EQUAL 1)
    _err("src/main.cpp names ::aboutToQuit ${_n} times; it must connect it exactly once, to EngineHost::stop")
else()
    string(FIND "${M}" "::aboutToQuit" _p)
    string(SUBSTRING "${M}" ${_p} 200 _conn)
    string(FIND "${_conn}" ";" _semi)
    if(NOT _semi EQUAL -1)
        string(SUBSTRING "${_conn}" 0 ${_semi} _conn)
    endif()
    string(FIND "${_conn}" "&lyra::engine::EngineHost::stop" _s)
    if(_s EQUAL -1)
        _err("the aboutToQuit connection in src/main.cpp does not name &lyra::engine::EngineHost::stop")
    endif()
endif()

# --- 2 ---------------------------------------------------------------------
_read("${ROOT}/src/engine/EngineHost.cpp" H)
string(FIND "${H}" "started(\"host-services\"" _hs)
if(_hs EQUAL -1)
    _err("src/engine/EngineHost.cpp records no host-services start step")
else()
    string(SUBSTRING "${H}" ${_hs} -1 _rest)
    string(FIND "${_rest}" "});" _end)
    if(_end EQUAL -1)
        _err("the host-services step has no end `});`")
    else()
        string(SUBSTRING "${_rest}" 0 ${_end} _body)
        string(FIND "${_body}" "shutdownServices(" _sd)
        string(FIND "${_body}" "registerTxIqSource(" _tx)
        if(_sd EQUAL -1)
            _err("the host-services step does not call shutdownServices(")
        elseif(_tx EQUAL -1)
            _err("the host-services step does not clear registerTxIqSource(")
        elseif(NOT _sd LESS _tx)
            _err("the host-services step must call shutdownServices( before registerTxIqSource(")
        endif()
    endif()
endif()

# --- 3 ---------------------------------------------------------------------
file(GLOB_RECURSE _engine LIST_DIRECTORIES false
     "${ROOT}/src/engine/*.h" "${ROOT}/src/engine/*.cpp" "${ROOT}/src/engine/*.mm")
foreach(_f IN LISTS _engine)
    _read("${_f}" _t)
    string(FIND "${_t}" "::aboutToQuit" _p)
    if(NOT _p EQUAL -1)
        file(RELATIVE_PATH _rel "${ROOT}" "${_f}")
        _err("${_rel} uses aboutToQuit (add a quit order step to EngineHost instead)")
    endif()
endforeach()

if(_fail)
    message(FATAL_ERROR "quit_order: failed")
endif()
message(STATUS "quit_order: ok (one aboutToQuit connection, to EngineHost::stop)")
