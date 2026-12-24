# LyraDSP: building the 81 WDSP 2.11 sources as a static library, plus the
# source check that guards it.  Including this file never touches the tree.
include_guard(GLOBAL)

enable_language(C)

set(LYRA_WDSP211_SOURCE_DIR
    "${CMAKE_SOURCE_DIR}/build/wdsp-macos/OpenHPSDR-wdsp/wdsp 2.11/Source"
    CACHE PATH "WDSP 2.11 'Source' directory")

find_library(LYRA_FFTW3_LIBRARY NAMES fftw3 HINTS /opt/homebrew/opt/fftw/lib)
find_path(LYRA_FFTW3_INCLUDE_DIR NAMES fftw3.h HINTS /opt/homebrew/opt/fftw/include)

# lyra_wdsp211_source_ok(<ok-var> <reason-var>)
function(lyra_wdsp211_source_ok ok_var reason_var)
    set(dir "${LYRA_WDSP211_SOURCE_DIR}")
    if(NOT IS_DIRECTORY "${dir}")
        set(${ok_var} FALSE PARENT_SCOPE)
        set(${reason_var} "WDSP 2.11 source not found at ${dir}" PARENT_SCOPE)
        return()
    endif()
    file(GLOB srcs "${dir}/*.c")
    list(LENGTH srcs n)
    if(NOT n EQUAL 81)
        set(${ok_var} FALSE PARENT_SCOPE)
        set(${reason_var} "${dir} is not WDSP 2.11: ${n} .c files, expected 81" PARENT_SCOPE)
        return()
    endif()
    set(version_ok FALSE)
    if(EXISTS "${dir}/version.c")
        file(READ "${dir}/version.c" version_text)
        if(version_text MATCHES "const int version = 211;")
            set(version_ok TRUE)
        endif()
    endif()
    if(NOT version_ok)
        set(${ok_var} FALSE PARENT_SCOPE)
        set(${reason_var} "${dir} is not WDSP 2.11: version.c does not say 211" PARENT_SCOPE)
        return()
    endif()
    set(${ok_var} TRUE PARENT_SCOPE)
    set(${reason_var} "" PARENT_SCOPE)
endfunction()

# lyra_require_wdsp211_source()
function(lyra_require_wdsp211_source)
    lyra_wdsp211_source_ok(_ok _reason)
    if(NOT _ok)
        message(FATAL_ERROR "${_reason}: run tools/build_wdsp_macos.sh, or pass "
            "-DLYRA_WDSP211_SOURCE_DIR=<path to 'wdsp 2.11/Source'>")
    endif()
endfunction()

# lyra_add_wdsp211_library(<name>): stock 2.11, static, hidden visibility.
function(lyra_add_wdsp211_library name)
    file(GLOB srcs CONFIGURE_DEPENDS "${LYRA_WDSP211_SOURCE_DIR}/*.c")
    add_library(${name} STATIC ${srcs})
    set_target_properties(${name} PROPERTIES
        POSITION_INDEPENDENT_CODE ON
        C_STANDARD 11
        C_EXTENSIONS ON
        OSX_ARCHITECTURES arm64)
    target_include_directories(${name} PRIVATE
        "${CMAKE_SOURCE_DIR}/third_party/wdsp_posix/include"
        "${LYRA_WDSP211_SOURCE_DIR}"
        "${LYRA_FFTW3_INCLUDE_DIR}")
    target_compile_options(${name} PRIVATE
        -O2 -UNDEBUG -ffp-contract=on -fvisibility=hidden
        -mmacosx-version-min=15.0
        "SHELL:-include ${CMAKE_SOURCE_DIR}/src/lyradsp/wdsp_static_prefix.h"
        -Wno-implicit-int -Wno-implicit-function-declaration
        -Wno-deprecated-non-prototype -Wno-incompatible-pointer-types
        -Wno-int-conversion -Wno-parentheses -Wno-unused-value
        -Wno-ignored-attributes)
    target_link_options(${name} PRIVATE -mmacosx-version-min=15.0)
    # WDSP 2.11 calls no fftwf_ function: fftw3 only.
    target_link_libraries(${name} PUBLIC "${LYRA_FFTW3_LIBRARY}")
endfunction()

# lyra_wdsp211_public_include(): copy wdsp.h alone, so no WDSP-internal header
# reaches a Lyra translation unit.  Sets LYRA_WDSP211_PUBLIC_INCLUDE_DIR.
function(lyra_wdsp211_public_include)
    set(out "${CMAKE_BINARY_DIR}/lyradsp/include")
    file(MAKE_DIRECTORY "${out}")
    configure_file("${LYRA_WDSP211_SOURCE_DIR}/wdsp.h" "${out}/wdsp.h" COPYONLY)
    set(LYRA_WDSP211_PUBLIC_INCLUDE_DIR "${out}" PARENT_SCOPE)
endfunction()
