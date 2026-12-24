# No raw MOX selectors in the facade or Swift layer.  Run by ctest:
#   cmake -DROOT=<repo> -P scratch/tx_no_raw_mox.cmake
#
# Transmit keying must go through the TX safety path (the watchdog and the
# interlocks), never through a bare facade or Swift setter that writes the
# MOX bit.  This scan keeps such a selector from coming back.
# Guards (same scan idiom as rx1_open_log_line.cmake):
# 1. src/bridge/* and Observatory/* (.swift .h .m .mm .c .cpp, dot
#    directories such as .build/ and .omc/ excluded) contain none of:
#    setMox, requestMox*, setTuneEnabled, setTwoToneEnabled.  These are name
#    bans, not call-syntax bans: a member pointer, a selector or a string
#    name is a hit too (only a longer identifier such as setMoxy is not).
# 2. Non-vacuity: LyraEngineFacade.h, LyraEngineFacadeConsole.mm and at
#    least one Observatory/**/*.swift file are in the scanned set (so a
#    moved Observatory/ cannot leave the scan green).
# `//` line comments are stripped first (newlines kept, so line numbers
# stay true).  Limits: a `//` inside a string literal hides the rest of that
# line (a false negative); /* */ block comments are not stripped (that can
# only add hits).  Each hit prints as
#   tx_no_raw_mox: <path>:<line>: <pattern>

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()

set(_fail 0)

file(GLOB_RECURSE _files RELATIVE "${ROOT}"
     "${ROOT}/src/bridge/*.swift" "${ROOT}/src/bridge/*.h"
     "${ROOT}/src/bridge/*.m" "${ROOT}/src/bridge/*.mm"
     "${ROOT}/src/bridge/*.c" "${ROOT}/src/bridge/*.cpp"
     "${ROOT}/Observatory/*.swift" "${ROOT}/Observatory/*.h"
     "${ROOT}/Observatory/*.m" "${ROOT}/Observatory/*.mm"
     "${ROOT}/Observatory/*.c" "${ROOT}/Observatory/*.cpp")
set(_scan "")
foreach(_f IN LISTS _files)
    if(NOT _f MATCHES "(^|/)\\.[^/]+/")
        list(APPEND _scan "${_f}")
    endif()
endforeach()

# Non-vacuity.
foreach(_must src/bridge/LyraEngineFacade.h src/bridge/LyraEngineFacadeConsole.mm)
    list(FIND _scan "${_must}" _idx)
    if(_idx EQUAL -1)
        message(FATAL_ERROR "tx_no_raw_mox: ${_must} is not in the scanned set (glob wrong?)")
    endif()
endforeach()
set(_swift 0)
foreach(_f IN LISTS _scan)
    if(_f MATCHES "^Observatory/.*\\.swift$")
        set(_swift 1)
    endif()
endforeach()
if(NOT _swift)
    message(FATAL_ERROR "tx_no_raw_mox: no Observatory/**/*.swift file in the scanned set (is Observatory/ missing or moved?)")
endif()

# <regex>|<keyword located inside a match, for the line number>
set(_pats
    "(^|[^A-Za-z0-9_])setMox([^A-Za-z0-9_]|$)|setMox"
    "requestMox|requestMox"
    "(^|[^A-Za-z0-9_])setTuneEnabled([^A-Za-z0-9_]|$)|setTuneEnabled"
    "(^|[^A-Za-z0-9_])setTwoToneEnabled([^A-Za-z0-9_]|$)|setTwoToneEnabled")

foreach(_f IN LISTS _scan)
    file(READ "${ROOT}/${_f}" M)
    string(REPLACE "\r" "" M "${M}")
    string(REGEX REPLACE "//[^\n]*" "" M "${M}")
    string(APPEND M "\n")
    foreach(_p IN LISTS _pats)
        string(FIND "${_p}" "|" _bar REVERSE)
        string(SUBSTRING "${_p}" 0 ${_bar} _re)
        math(EXPR _k0 "${_bar} + 1")
        string(SUBSTRING "${_p}" ${_k0} -1 _kw)
        set(_off 0)
        set(_rest "${M}")
        while(1)
            string(REGEX MATCH "${_re}" _m "${_rest}")
            if(_m STREQUAL "")
                break()
            endif()
            string(FIND "${_rest}" "${_m}" _at)
            string(FIND "${_m}" "${_kw}" _in)
            math(EXPR _pos "${_off} + ${_at} + ${_in}")
            string(SUBSTRING "${M}" 0 ${_pos} _prefix)
            string(REGEX REPLACE "[^\n]" "" _nl "${_prefix}")
            string(LENGTH "${_nl}" _nn)
            math(EXPR _line "${_nn} + 1")
            message(SEND_ERROR "tx_no_raw_mox: ${_f}:${_line}: ${_kw}")
            set(_fail 1)
            string(LENGTH "${_m}" _ml)
            math(EXPR _adv "${_at} + ${_ml}")
            math(EXPR _off "${_off} + ${_adv}")
            string(SUBSTRING "${_rest}" ${_adv} -1 _rest)
        endwhile()
    endforeach()
endforeach()

if(_fail)
    message(FATAL_ERROR "tx_no_raw_mox: FAILED")
endif()
message(STATUS "tx_no_raw_mox: ok")
