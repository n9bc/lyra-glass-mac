# cmake -P driver.  Args: BUILD DIR MODE EXPECT_SUCCESS EXPECT_REGEX
foreach(v BUILD DIR MODE EXPECT_SUCCESS EXPECT_REGEX)
    if(NOT DEFINED ${v})
        message(FATAL_ERROR "run_check.cmake: ${v} not set")
    endif()
endforeach()

get_filename_component(_here "${CMAKE_CURRENT_LIST_DIR}" ABSOLUTE)
file(REMOVE_RECURSE "${BUILD}")
execute_process(
    COMMAND "${CMAKE_COMMAND}" -S "${_here}" -B "${BUILD}"
            "-DLYRA_WDSP211_SOURCE_DIR=${DIR}" "-DMODE=${MODE}"
    RESULT_VARIABLE _rc
    OUTPUT_VARIABLE _out
    ERROR_VARIABLE _err)

# CMake wraps FATAL_ERROR text: collapse whitespace before matching.
string(REGEX REPLACE "[ \t\r\n]+" " " _text "${_out} ${_err}")

if(EXPECT_SUCCESS AND NOT _rc EQUAL 0)
    message(FATAL_ERROR "expected configure to succeed, rc=${_rc}: ${_text}")
endif()
if(NOT EXPECT_SUCCESS AND _rc EQUAL 0)
    message(FATAL_ERROR "expected configure to fail, but it succeeded: ${_text}")
endif()
if(NOT _text MATCHES "${EXPECT_REGEX}")
    message(FATAL_ERROR "output does not match '${EXPECT_REGEX}': ${_text}")
endif()
