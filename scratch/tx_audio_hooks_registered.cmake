# Every transmit-audio hook declared in wire/CMaster.h is connected somewhere.
#   cmake -DSRC=<repo>/src -P scratch/tx_audio_hooks_registered.cmake
#
# A hook nobody registers fails silently: the pump skips a null pointer, so
# the transmitter works and only the listener goes quiet.  That is how the MON
# monitor and the terrain's transmit voice were lost with the VAC code.
# Guard: for each `SendpTx*` declared in CMaster.h, some other file under src/
# calls it with `&something` (a `nullptr` call only disconnects).  Comments are
# stripped first, and the monitor tap must be among the hooks found, so a moved
# or reshaped header cannot leave the scan green.
if(NOT SRC)
    message(FATAL_ERROR "pass -DSRC=<repo>/src")
endif()

file(READ "${SRC}/wire/CMaster.h" H)
string(REGEX REPLACE "//[^\n]*" "" H "${H}")
string(REGEX MATCHALL "SendpTx[A-Za-z0-9]+" _hooks "${H}")
list(REMOVE_DUPLICATES _hooks)
if(NOT "SendpTxMonitorTap" IN_LIST _hooks)
    message(FATAL_ERROR "tx_audio_hooks: SendpTxMonitorTap is not declared in wire/CMaster.h (moved?)")
endif()

file(GLOB_RECURSE _files "${SRC}/*.cpp" "${SRC}/*.mm")
set(_all "")
foreach(_f IN LISTS _files)
    file(READ "${_f}" M)
    string(REGEX REPLACE "//[^\n]*" "" M "${M}")
    string(APPEND _all "${M}\n")
endforeach()

set(_fail 0)
foreach(_h IN LISTS _hooks)
    string(REGEX MATCH "${_h}[ \t\n]*\\([ \t\n]*&" _m "${_all}")
    if(_m STREQUAL "")
        message(SEND_ERROR "tx_audio_hooks: nothing connects ${_h}")
        set(_fail 1)
    endif()
endforeach()
if(_fail)
    message(FATAL_ERROR "tx_audio_hooks: FAILED")
endif()
list(LENGTH _hooks _n)
message(STATUS "tx_audio_hooks: ok (${_n} hooks connected)")
