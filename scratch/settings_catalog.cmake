# Every typed settings catalog header is in src/settings_catalog.h
# (qt-free-engine ticket 04), so the real-plist test sees every row.
# Run by ctest:
#   cmake -DROOT=<repo> -P scratch/settings_catalog.cmake
#
# A catalog header is src/**/<name>_settings.h.  Each must appear as an
# #include in src/settings_catalog.h (path relative to src/).
# Non-vacuity: src/genslots_settings.h must be found.

if(NOT ROOT)
    message(FATAL_ERROR "pass -DROOT=<repo>")
endif()

file(GLOB_RECURSE _hdrs LIST_DIRECTORIES false RELATIVE "${ROOT}/src" "${ROOT}/src/*_settings.h")
if(NOT "genslots_settings.h" IN_LIST _hdrs)
    message(FATAL_ERROR "settings_catalog: src/genslots_settings.h not found (scan is vacuous)")
endif()
file(READ "${ROOT}/src/settings_catalog.h" _all)
string(REGEX REPLACE "//[^\n]*" "" _all "${_all}")
set(_fail 0)
foreach(_h IN LISTS _hdrs)
    if(NOT _all MATCHES "#[ \t]*include[ \t]*\"${_h}\"")
        message(SEND_ERROR "settings_catalog: src/${_h} is not included by src/settings_catalog.h")
        set(_fail 1)
    endif()
endforeach()
if(_fail)
    message(FATAL_ERROR "settings_catalog: catalog headers missing (see above)")
endif()
list(LENGTH _hdrs _n)
message(STATUS "settings_catalog: ok (${_n} catalog headers)")
