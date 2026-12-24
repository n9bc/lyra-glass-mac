# RX1 channel-open log line.  Run by ctest:
#   cmake -DSRC=<repo>/src -P scratch/rx1_open_log_line.cmake
#
# openRx1() logs "[wdsp] channel 0 opened (...)".  The line once
# hard-coded the first-light values (192k IQ -> 48k audio, USB 200-3000 Hz,
# AGC MED thr -100 dBFS), so after the saved mode, filter and AGC were
# restored it reported a configuration the channel was not running.
# Guards (same body-scan idiom as rx1_mode_startup_seed.cmake):
# 1. `channel 0 opened` occurs exactly once in wdsp_engine.cpp.
# 2. Its emitLog(...) statement carries none of the old literals and is
#    built from the live state: cfg_.inRate, cfg_.outRate, mode_,
#    agcMode_, agcThreshDb_ and the passband edges rxLo / rxHi.
# 3. Those edges come from `computePassband(&rxLo, &rxHi);` (the values
#    applyModeFilter() pushed to WDSP), placed after the previous
#    emitLog( and before this one.
# ("binaural mono" stays literal: openRx1 always calls
# SetRXAPanelBinaural(channel_, 0).)
# `//` line comments are stripped first.

if(NOT SRC)
    message(FATAL_ERROR "pass -DSRC=<repo>/src")
endif()

set(_fail 0)

file(READ "${SRC}/wdsp_engine.cpp" M)
string(REPLACE "\r" "" M "${M}")
string(REGEX REPLACE "//[^\n]*" "" M "${M}")

# 1. Exactly one occurrence.
string(REGEX MATCHALL "channel 0 opened" _hits "${M}")
list(LENGTH _hits _n)
if(NOT _n EQUAL 1)
    message(SEND_ERROR "rx1_open_log_line: expected exactly one `channel 0 opened` in wdsp_engine.cpp, found ${_n}")
    set(_fail 1)
else()
    # 2. Slice the emitLog( ... ); statement around it.
    string(FIND "${M}" "channel 0 opened" _p)
    string(SUBSTRING "${M}" 0 ${_p} _head)
    string(FIND "${_head}" "emitLog(" _s REVERSE)
    string(SUBSTRING "${M}" ${_p} -1 _tail)
    # The statement ends at `);` + newline (the log text itself has "); ").
    string(FIND "${_tail}" ");\n" _e)
    if(_s EQUAL -1 OR _e EQUAL -1)
        message(SEND_ERROR "rx1_open_log_line: could not slice the emitLog(...) statement")
        set(_fail 1)
    else()
        math(EXPR _len "${_p} + ${_e} + 2 - ${_s}")
        string(SUBSTRING "${M}" ${_s} ${_len} _stmt)

        foreach(_lit "192k" "48k" "USB" "200-3000" "AGC MED" "-100 dBFS")
            string(FIND "${_stmt}" "${_lit}" _x)
            if(NOT _x EQUAL -1)
                message(SEND_ERROR "rx1_open_log_line: hard-coded `${_lit}` in the channel-open log line")
                set(_fail 1)
            endif()
        endforeach()

        foreach(_id "cfg_.inRate" "cfg_.outRate" "arg(mode_)" "agcMode_"
                    "agcThreshDb_" "rxLo" "rxHi")
            string(FIND "${_stmt}" "${_id}" _x)
            if(_x EQUAL -1)
                message(SEND_ERROR "rx1_open_log_line: the channel-open log line does not use `${_id}`")
                set(_fail 1)
            endif()
        endforeach()

        # 3. The edges are computed between the previous emitLog( and this one.
        string(SUBSTRING "${M}" 0 ${_s} _before)
        string(FIND "${_before}" "emitLog(" _prev REVERSE)
        if(_prev EQUAL -1)
            set(_prev 0)
        endif()
        string(SUBSTRING "${_before}" ${_prev} -1 _region)
        string(FIND "${_region}" "computePassband(&rxLo, &rxHi);" _c)
        if(_c EQUAL -1)
            message(SEND_ERROR "rx1_open_log_line: `computePassband(&rxLo, &rxHi);` must precede the channel-open log line")
            set(_fail 1)
        endif()
    endif()
endif()

if(_fail)
    message(FATAL_ERROR "rx1_open_log_line: FAILED")
endif()
message(STATUS "rx1_open_log_line: ok")
