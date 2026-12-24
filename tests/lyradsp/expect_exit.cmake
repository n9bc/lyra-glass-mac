# cmake -P driver: run a command and check its exit code and output.
#   CMD           the command, a ;-list (program first)
#   DIR           the working directory to run it in
#   EXPECT_CODE   the exit code it must return
#   EXPECT_REGEX  a regex its stdout + stderr must match
#   EXPECT_FILE, EXPECT_FILE_TEXT   optional: afterwards EXPECT_FILE must
#                 exist and hold exactly EXPECT_FILE_TEXT
foreach(v CMD DIR EXPECT_CODE EXPECT_REGEX)
    if(NOT DEFINED ${v})
        message(FATAL_ERROR "expect_exit.cmake: ${v} not set")
    endif()
endforeach()
if(DEFINED EXPECT_FILE AND NOT DEFINED EXPECT_FILE_TEXT)
    message(FATAL_ERROR "expect_exit.cmake: EXPECT_FILE needs EXPECT_FILE_TEXT")
endif()

execute_process(
    COMMAND ${CMD}
    WORKING_DIRECTORY "${DIR}"
    RESULT_VARIABLE _rc
    OUTPUT_VARIABLE _out
    ERROR_VARIABLE _err)
set(_text "${_out}${_err}")
message(STATUS "exit code ${_rc}; output:\n${_text}")

if(NOT _rc STREQUAL "${EXPECT_CODE}")
    message(FATAL_ERROR "expected exit code ${EXPECT_CODE}, got ${_rc}")
endif()
if(NOT _text MATCHES "${EXPECT_REGEX}")
    message(FATAL_ERROR "output does not match '${EXPECT_REGEX}'")
endif()
if(DEFINED EXPECT_FILE)
    if(NOT EXISTS "${EXPECT_FILE}")
        message(FATAL_ERROR "${EXPECT_FILE} no longer exists")
    endif()
    file(READ "${EXPECT_FILE}" _file_text)
    if(NOT _file_text STREQUAL "${EXPECT_FILE_TEXT}")
        message(FATAL_ERROR "${EXPECT_FILE} changed: it holds '${_file_text}', "
            "expected '${EXPECT_FILE_TEXT}'")
    endif()
endif()
