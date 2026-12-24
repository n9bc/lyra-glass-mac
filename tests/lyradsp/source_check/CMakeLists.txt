# Minimal project driven by run_check.cmake: exercises the WDSP 2.11 source
# check in cmake/LyraWdsp211.cmake.  -DMODE=require | probe.
cmake_minimum_required(VERSION 3.21)
project(lyradsp_source_check C)

include("${CMAKE_CURRENT_SOURCE_DIR}/../../../cmake/LyraWdsp211.cmake")

if(MODE STREQUAL "require")
    lyra_require_wdsp211_source()
elseif(MODE STREQUAL "probe")
    lyra_wdsp211_source_ok(_ok _reason)
    message(STATUS "probe: ${_ok} ${_reason}")
else()
    message(FATAL_ERROR "MODE must be require or probe")
endif()
