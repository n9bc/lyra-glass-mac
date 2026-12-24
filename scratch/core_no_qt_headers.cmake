# The lyra::core seams have Qt-free interfaces (qt-free-engine ticket 04).
# Run by ctest:
#   cmake -DROOT=<repo> -P scratch/core_no_qt_headers.cmake
#
# Every header under src/core (any depth) is read with `//` and `/* */`
# comments stripped.  It must not include a Qt header (<Q...>, <Qt...>,
# "Q...") and must not name a Qt type or macro: an identifier Q followed by
# an upper-case letter (QString, QObject, Q_OBJECT, QT_...), unless a
# src/core header declares that name itself (class, struct, enum or using:
# e.g. the QSettingsStore adapter is ours).  The .cpp files may use Qt until
# ticket 06 swaps the implementations.
#
# Non-vacuity: src/core/Timer.h must exist and be scanned.

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()

file(GLOB_RECURSE _hdrs LIST_DIRECTORIES false
     "${ROOT}/src/core/*.h" "${ROOT}/src/core/*.hpp")
# Names src/core declares itself.
set(_ours "")
foreach(_f IN LISTS _hdrs)
    file(READ "${_f}" _t)
    string(REGEX MATCHALL "(class|struct|enum|using)[ \t]+(class[ \t]+)?Q[A-Za-z0-9_]*" _decls "${_t}")
    foreach(_d IN LISTS _decls)
        string(REGEX REPLACE ".*[ \t](Q[A-Za-z0-9_]*)$" "\\1" _n "${_d}")
        list(APPEND _ours "${_n}")
    endforeach()
endforeach()

set(_fail 0)
set(_sawTimer 0)
foreach(_f IN LISTS _hdrs)
    file(RELATIVE_PATH _rel "${ROOT}" "${_f}")
    if(_rel STREQUAL "src/core/Timer.h")
        set(_sawTimer 1)
    endif()
    file(READ "${_f}" _t)
    string(REPLACE "\r" "" _t "${_t}")
    # Block comments first (non-greedy is not available: strip one at a
    # time), then line comments.
    while(_t MATCHES "/\\*")
        string(FIND "${_t}" "/*" _a)
        string(FIND "${_t}" "*/" _b)
        if(_b LESS _a)
            message(SEND_ERROR "core_no_qt_headers: ${_rel}: stray */")
            set(_fail 1)
            break()
        endif()
        if(_b EQUAL -1)
            string(SUBSTRING "${_t}" 0 ${_a} _t)
        else()
            math(EXPR _e "${_b} + 2")
            string(SUBSTRING "${_t}" 0 ${_a} _pre)
            string(SUBSTRING "${_t}" ${_e} -1 _post)
            set(_t "${_pre}${_post}")
        endif()
    endwhile()
    string(REGEX REPLACE "//[^\n]*" "" _t "${_t}")
    if(_t MATCHES "#[ \t]*include[ \t]*[<\"](Q|Qt)[A-Za-z]")
        message(SEND_ERROR "core_no_qt_headers: ${_rel} includes a Qt header (${CMAKE_MATCH_0})")
        set(_fail 1)
    endif()
    string(REGEX MATCHALL "(^|[^A-Za-z0-9_])Q[A-Z_][A-Za-z0-9_]*" _ids "${_t}")
    foreach(_id IN LISTS _ids)
        string(REGEX REPLACE "^[^Q]*" "" _id "${_id}")
        if(NOT _id IN_LIST _ours)
            message(SEND_ERROR "core_no_qt_headers: ${_rel} names Qt identifier `${_id}`")
            set(_fail 1)
        endif()
    endforeach()
endforeach()

if(NOT _sawTimer)
    message(FATAL_ERROR "core_no_qt_headers: src/core/Timer.h was not scanned (scan is vacuous)")
endif()
if(_fail)
    message(FATAL_ERROR "core_no_qt_headers: Qt in a lyra::core header (see above)")
endif()
list(LENGTH _hdrs _n)
message(STATUS "core_no_qt_headers: ok (${_n} headers)")
