# LyraDSP test harness.  Build + run:
#   cmake --build build --target lyradsp_tests && ctest --test-dir build -L lyradsp --output-on-failure
# Tests are plain main() programs: exit 0 pass, 1 fail, 77 skip, 2 environment.
include("${CMAKE_SOURCE_DIR}/cmake/LyraWdsp211.cmake")

# Plain C/C++ programs: no Qt moc/uic pass for these targets.
set(CMAKE_AUTOMOC OFF)
set(CMAKE_AUTOUIC OFF)

add_custom_target(lyradsp_tests)

# lyradsp_add_test(<name> SOURCES ... [LIBS ...] [INCLUDES ...] [ARGS ...]
#     [WORKING_DIRECTORY <dir>] [HOST_TARGET] [NO_TEST] [RUN_SERIAL]
#     [FIXTURES_SETUP ...] [FIXTURES_REQUIRED ...])
function(lyradsp_add_test name)
    cmake_parse_arguments(T "HOST_TARGET;NO_TEST;RUN_SERIAL" "WORKING_DIRECTORY"
        "SOURCES;LIBS;INCLUDES;ARGS;FIXTURES_SETUP;FIXTURES_REQUIRED" ${ARGN})
    add_executable(${name} EXCLUDE_FROM_ALL ${T_SOURCES})
    target_include_directories(${name} PRIVATE
        "${CMAKE_SOURCE_DIR}/src"
        ${T_INCLUDES})
    # -iquote, not -I: support/signal.h must not shadow the SDK's <signal.h>.
    target_compile_options(${name} PRIVATE
        "SHELL:-iquote \"${CMAKE_SOURCE_DIR}/tests/lyradsp/support\"")
    if(T_LIBS)
        target_link_libraries(${name} PRIVATE ${T_LIBS})
    endif()
    if(NOT T_HOST_TARGET)
        target_compile_options(${name} PRIVATE -mmacosx-version-min=15.0)
        target_link_options(${name} PRIVATE -mmacosx-version-min=15.0)
    endif()
    add_dependencies(lyradsp_tests ${name})
    if(T_NO_TEST)
        return()
    endif()
    set(wd "${CMAKE_CURRENT_BINARY_DIR}")
    if(T_WORKING_DIRECTORY)
        set(wd "${T_WORKING_DIRECTORY}")
        file(MAKE_DIRECTORY "${wd}")
    endif()
    add_test(NAME ${name} COMMAND ${name} ${T_ARGS} WORKING_DIRECTORY "${wd}")
    set_tests_properties(${name} PROPERTIES LABELS lyradsp SKIP_RETURN_CODE 77)
    if(T_RUN_SERIAL)
        set_tests_properties(${name} PROPERTIES RUN_SERIAL TRUE)
    endif()
    if(T_FIXTURES_SETUP)
        set_tests_properties(${name} PROPERTIES FIXTURES_SETUP "${T_FIXTURES_SETUP}")
    endif()
    if(T_FIXTURES_REQUIRED)
        set_tests_properties(${name} PROPERTIES FIXTURES_REQUIRED "${T_FIXTURES_REQUIRED}")
    endif()
endfunction()

set(LYRA_WDSP_DYLIB_FOR_TESTS "${CMAKE_BINARY_DIR}/_native/libwdsp.dylib")

lyra_wdsp211_source_ok(_wdsp211_ok _wdsp211_reason)
set(_lyradsp_fftw_ok TRUE)
if(NOT LYRA_FFTW3_LIBRARY OR NOT LYRA_FFTW3_INCLUDE_DIR)
    set(_lyradsp_fftw_ok FALSE)
endif()
# The tests the gates below leave out; keep these lists in step with the
# registrations.  lyradsp_fpcr_inherit and the lyradsp_source_check_* tests
# always register.
set(_lyradsp_dylib_tests
    lyradsp_wdsp211_entry_points lyradsp_exchange_timing lyradsp_golden
    lyradsp_runner_rejects_override_files lyradsp_runner_requires_wisdom
    lyradsp_runner_rejects_bad_wisdom lyradsp_driver_detects_wisdom_growth)
if(NOT _wdsp211_ok)
    set(_lyradsp_skipped ${_lyradsp_dylib_tests})
    set(_lyradsp_skip "${_wdsp211_reason}")
    set(_lyradsp_fix "run tools/build_wdsp_macos.sh")
elseif(NOT _lyradsp_fftw_ok)
    set(_lyradsp_skipped ${_lyradsp_dylib_tests})
    set(_lyradsp_skip "FFTW3 not found (LYRA_FFTW3_LIBRARY / LYRA_FFTW3_INCLUDE_DIR)")
    set(_lyradsp_fix "brew install fftw")
elseif(NOT EXISTS "${LYRA_WDSP_DYLIB_FOR_TESTS}")
    set(_lyradsp_skipped ${_lyradsp_dylib_tests})
    set(_lyradsp_skip "${LYRA_WDSP_DYLIB_FOR_TESTS} is missing")
    set(_lyradsp_fix "run tools/build_wdsp_macos.sh")
endif()
if(_lyradsp_skip)
    list(JOIN _lyradsp_skipped ", " _lyradsp_skipped_text)
    message(STATUS "LyraDSP tests skipped (${_lyradsp_skip}; ${_lyradsp_fix}): "
        "${_lyradsp_skipped_text}")
endif()

# --- tests that need nothing from the WDSP tree ---------------------------
lyradsp_add_test(lyradsp_fpcr_inherit
    SOURCES test_fpcr_inherit.c
    INCLUDES "${CMAKE_SOURCE_DIR}/third_party/wdsp_posix/include")

# --- source-check tests (configure a throwaway project) -------------------
set(_sc_root "${CMAKE_BINARY_DIR}/lyradsp/source_check")
set(_sc_fix  "${_sc_root}/fixtures")
file(REMOVE_RECURSE "${_sc_fix}")

function(_lyradsp_make_fixture dir empty_count version)
    file(MAKE_DIRECTORY "${dir}")
    foreach(i RANGE 1 ${empty_count})
        file(WRITE "${dir}/f${i}.c" "")
    endforeach()
    file(WRITE "${dir}/version.c" "const int version = ${version};\n")
endfunction()
_lyradsp_make_fixture("${_sc_fix}/count" 79 211)     # 80 files
_lyradsp_make_fixture("${_sc_fix}/version" 80 200)   # 81 files

function(_lyradsp_source_check name dir mode success regex)
    add_test(NAME lyradsp_source_check_${name}
        COMMAND "${CMAKE_COMMAND}"
            "-DBUILD=${_sc_root}/build_${name}" "-DDIR=${dir}" "-DMODE=${mode}"
            "-DEXPECT_SUCCESS=${success}" "-DEXPECT_REGEX=${regex}"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/source_check/run_check.cmake")
    set_tests_properties(lyradsp_source_check_${name} PROPERTIES LABELS lyradsp)
endfunction()
_lyradsp_source_check(missing "${_sc_fix}/does_not_exist" require FALSE
    "WDSP 2\\.11 source not found")
_lyradsp_source_check(count "${_sc_fix}/count" require FALSE
    "80 \\.c files, expected 81")
_lyradsp_source_check(version "${_sc_fix}/version" require FALSE
    "version\\.c does not say 211")
_lyradsp_source_check(probe "${_sc_fix}/does_not_exist" probe TRUE
    "probe: FALSE WDSP 2\\.11 source not found")

# --- tests that need the 2.11 tree, FFTW and/or the stock dylib -----------
if(_wdsp211_ok AND _lyradsp_fftw_ok)
    lyra_wdsp211_public_include()
    if(EXISTS "${LYRA_WDSP_DYLIB_FOR_TESTS}")
        lyradsp_add_test(lyradsp_wdsp211_entry_points
            SOURCES test_wdsp211_entry_points.cpp
            HOST_TARGET
            INCLUDES "${LYRA_WDSP211_PUBLIC_INCLUDE_DIR}"
            LIBS "${LYRA_WDSP_DYLIB_FOR_TESTS}")
        set_target_properties(lyradsp_wdsp211_entry_points PROPERTIES
            BUILD_RPATH "${CMAKE_BINARY_DIR}/_native")

        # --- the chain driver, the reference runner and the goldens --------
        # Every test that drives a channel runs serially: the driver's sleeps
        # are margins against scheduling delay, not synchronization.
        set(_lyradsp_wisdom_dir "${CMAKE_SOURCE_DIR}/tests/lyradsp/data/")
        set(_lyradsp_driver_sources
            support/chain_cases.cpp
            support/chain_driver.cpp
            support/golden_io.cpp)
        set(_lyradsp_driver_includes
            "${LYRA_WDSP211_PUBLIC_INCLUDE_DIR}" "${LYRA_FFTW3_INCLUDE_DIR}")
        set(_lyradsp_driver_libs
            "${LYRA_WDSP_DYLIB_FOR_TESTS}" "${LYRA_FFTW3_LIBRARY}")

        lyradsp_add_test(lyradsp_exchange_timing
            SOURCES test_exchange_timing.cpp ${_lyradsp_driver_sources}
            HOST_TARGET
            RUN_SERIAL
            INCLUDES ${_lyradsp_driver_includes}
            LIBS ${_lyradsp_driver_libs}
            ARGS "${_lyradsp_wisdom_dir}"
            WORKING_DIRECTORY "${CMAKE_BINARY_DIR}/lyradsp/run-timing")
        set_target_properties(lyradsp_exchange_timing PROPERTIES
            BUILD_RPATH "${CMAKE_BINARY_DIR}/_native")

        # The reference runner: built with the tests, run by the tests below.
        lyradsp_add_test(lyradsp_ref_runner
            SOURCES ref_runner.cpp ${_lyradsp_driver_sources}
            HOST_TARGET
            NO_TEST
            INCLUDES ${_lyradsp_driver_includes}
            LIBS ${_lyradsp_driver_libs})
        set_target_properties(lyradsp_ref_runner PROPERTIES
            BUILD_RPATH "${CMAKE_BINARY_DIR}/_native")

        # The goldens later tasks compare against.  Golden files stay in the
        # build tree.
        set(_lyradsp_run_ref "${CMAKE_BINARY_DIR}/lyradsp/run-ref")
        file(MAKE_DIRECTORY "${_lyradsp_run_ref}")
        add_test(NAME lyradsp_golden
            COMMAND lyradsp_ref_runner --golden "${_lyradsp_wisdom_dir}"
                "${CMAKE_BINARY_DIR}/lyradsp/golden"
            WORKING_DIRECTORY "${_lyradsp_run_ref}")
        set_tests_properties(lyradsp_golden PROPERTIES
            LABELS lyradsp SKIP_RETURN_CODE 77 RUN_SERIAL TRUE
            FIXTURES_SETUP lyradsp_golden)

        # _lyradsp_runner_expect_exit(<name> <dir> <code> <regex> ARGS ...
        #     [EXPECT_FILE <file> EXPECT_FILE_TEXT <text>]): the runner, run
        # in <dir> through expect_exit.cmake.
        function(_lyradsp_runner_expect_exit name dir code regex)
            cmake_parse_arguments(E "" "EXPECT_FILE;EXPECT_FILE_TEXT" "ARGS" ${ARGN})
            if(E_UNPARSED_ARGUMENTS OR NOT E_ARGS)
                message(FATAL_ERROR "_lyradsp_runner_expect_exit(${name}): "
                    "unexpected '${E_UNPARSED_ARGUMENTS}' or no ARGS")
            endif()
            set(extra "")
            if(E_EXPECT_FILE)
                list(APPEND extra "-DEXPECT_FILE=${E_EXPECT_FILE}"
                    "-DEXPECT_FILE_TEXT=${E_EXPECT_FILE_TEXT}")
            endif()
            # A quoted "-DCMD=a;b" reaches the script as the list a;b.
            set(cmd "$<TARGET_FILE:lyradsp_ref_runner>" ${E_ARGS})
            add_test(NAME ${name}
                COMMAND "${CMAKE_COMMAND}" "-DCMD=${cmd}" "-DDIR=${dir}"
                    "-DEXPECT_CODE=${code}" "-DEXPECT_REGEX=${regex}" ${extra}
                    -P "${CMAKE_CURRENT_SOURCE_DIR}/expect_exit.cmake")
            set_tests_properties(${name} PROPERTIES LABELS lyradsp RUN_SERIAL TRUE)
        endfunction()

        # An override file in the working directory: refused before any case.
        set(_dir "${CMAKE_BINARY_DIR}/lyradsp/run-dirty")
        file(REMOVE_RECURSE "${_dir}")
        file(MAKE_DIRECTORY "${_dir}")
        file(WRITE "${_dir}/calculus" "")
        _lyradsp_runner_expect_exit(lyradsp_runner_rejects_override_files
            "${_dir}" 2 "calculus"
            ARGS --golden "${_lyradsp_wisdom_dir}" "${_dir}/golden")

        # No wisdom file: refused, and WDSPwisdom never builds one.
        set(_dir "${CMAKE_BINARY_DIR}/lyradsp/run-nowisdom")
        set(_wisdom "${CMAKE_BINARY_DIR}/lyradsp/wisdom-empty")
        file(REMOVE_RECURSE "${_dir}" "${_wisdom}")
        file(MAKE_DIRECTORY "${_dir}" "${_wisdom}")
        _lyradsp_runner_expect_exit(lyradsp_runner_requires_wisdom
            "${_dir}" 2 "wdspWisdom01"
            ARGS --golden "${_wisdom}/" "${_dir}/golden")

        # A wisdom file FFTW rejects: refused, and left as it was.
        set(_dir "${CMAKE_BINARY_DIR}/lyradsp/run-badwisdom")
        set(_wisdom "${CMAKE_BINARY_DIR}/lyradsp/wisdom-bad")
        file(REMOVE_RECURSE "${_dir}" "${_wisdom}")
        file(MAKE_DIRECTORY "${_dir}" "${_wisdom}")
        file(WRITE "${_wisdom}/wdspWisdom01" "not wisdom")
        _lyradsp_runner_expect_exit(lyradsp_runner_rejects_bad_wisdom
            "${_dir}" 2 "--make-wisdom"
            ARGS --golden "${_wisdom}/" "${_dir}/golden"
            EXPECT_FILE "${_wisdom}/wdspWisdom01"
            EXPECT_FILE_TEXT "not wisdom")

        lyradsp_add_test(lyradsp_driver_detects_wisdom_growth
            SOURCES test_wisdom_growth.cpp ${_lyradsp_driver_sources}
            HOST_TARGET
            RUN_SERIAL
            INCLUDES ${_lyradsp_driver_includes}
            LIBS ${_lyradsp_driver_libs}
            ARGS "${_lyradsp_wisdom_dir}"
            WORKING_DIRECTORY "${CMAKE_BINARY_DIR}/lyradsp/run-wisdom-growth")
        set_target_properties(lyradsp_driver_detects_wisdom_growth PROPERTIES
            BUILD_RPATH "${CMAKE_BINARY_DIR}/_native")
    endif()
endif()
