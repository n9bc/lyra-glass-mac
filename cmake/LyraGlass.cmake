# Lyra Glass.app: the same engine as the lyra target, with the glass cards of Glass/ as its UI.
#
# It links lyra's own compiled objects, bar the two that differ: main.cpp (recompiled for the app name, the only
# file that reads LYRA_APP_NAME) and ObservatoryWindow.mm (Glass/GlassWindow.mm defines the same functions).
# Swift is one module, because the console's types are internal: the Observatory sources plus Glass/.

file(GLOB GLASS_SWIFT CONFIGURE_DEPENDS Glass/*.swift)
set(GLASS_GEN "${CMAKE_BINARY_DIR}/glass")
file(MAKE_DIRECTORY "${GLASS_GEN}")

add_custom_command(
    OUTPUT "${GLASS_GEN}/libLyraGlass.a" "${GLASS_GEN}/LyraGlass-Swift.h"
    COMMAND swiftc ${OBSERVATORY_SWIFT_SOURCES} ${GLASS_SWIFT}
        -module-name LyraGlass
        -emit-objc-header -emit-objc-header-path "${GLASS_GEN}/LyraGlass-Swift.h"
        -import-objc-header "${CMAKE_SOURCE_DIR}/src/bridge/Observatory-Bridging-Header.h"
        -target arm64-apple-macos26.0 -sdk "${OBSERVATORY_SDK_PATH}"
        -D LYRA_BRIDGE -swift-version 6 -O -wmo
        -emit-library -static -o "${GLASS_GEN}/libLyraGlass.a"
        -Xcc "-I${CMAKE_SOURCE_DIR}/src/bridge"
    DEPENDS ${OBSERVATORY_SWIFT_SOURCES} ${GLASS_SWIFT}
        src/bridge/Observatory-Bridging-Header.h
        src/bridge/LyraEngineFacade.h
        src/bridge/LyraEngineFacadeSettings.h
        src/bridge/LyraEngineFacadeBandPlan.h
        src/bridge/LyraEngineFacadeBandReplay.h
        src/bridge/LyraEngineFacadePanels.h
    WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}"
    COMMENT "Compiling the Lyra Glass Swift module"
    VERBATIM)
add_custom_target(glass_swift DEPENDS "${GLASS_GEN}/libLyraGlass.a")

# Its own icon, drawn by Glass/icon/draw-icon.swift.
set(GLASS_ICNS "${CMAKE_SOURCE_DIR}/Glass/icon/LyraGlass.icns")
# The words of its Help window (Glass/GlassHelp.swift).
set(GLASS_HELP "${CMAKE_SOURCE_DIR}/docs/help/LYRA_GLASS.md")
set_source_files_properties(${GLASS_ICNS} ${GLASS_HELP} PROPERTIES MACOSX_PACKAGE_LOCATION "Resources")

add_executable(lyra_glass MACOSX_BUNDLE
    src/main.cpp
    Glass/GlassWindow.mm
    "$<FILTER:$<TARGET_OBJECTS:lyra>,EXCLUDE,/src/(main\\.cpp|bridge/ObservatoryWindow\\.mm)\\.o$>"
    "${GLASS_ICNS}" "${GLASS_HELP}" ${LYRA_LOGGER_DATA})
add_dependencies(lyra_glass glass_swift lyra)
set_target_properties(lyra_glass PROPERTIES AUTOMOC OFF)
set_source_files_properties(Glass/GlassWindow.mm PROPERTIES COMPILE_OPTIONS -fobjc-arc)

target_include_directories(lyra_glass PRIVATE src "${GLASS_GEN}")
target_compile_options(lyra_glass PRIVATE -fdeclspec)
get_target_property(GLASS_DEFS lyra COMPILE_DEFINITIONS)
list(FILTER GLASS_DEFS EXCLUDE REGEX "^LYRA_APP_NAME=")
target_compile_definitions(lyra_glass PRIVATE ${GLASS_DEFS} LYRA_APP_NAME="Lyra-Glass")
get_target_property(GLASS_LIBS lyra LINK_LIBRARIES)
list(REMOVE_ITEM GLASS_LIBS "${CMAKE_BINARY_DIR}/libObservatory.a")
target_link_libraries(lyra_glass PRIVATE "${GLASS_GEN}/libLyraGlass.a" ${GLASS_LIBS})

set_target_properties(lyra_glass PROPERTIES
    OUTPUT_NAME "Lyra Glass"
    MACOSX_BUNDLE_BUNDLE_NAME "Lyra Glass"
    MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
    MACOSX_BUNDLE_GUI_IDENTIFIER "com.n9bc.lyra-glass"
    MACOSX_BUNDLE_COPYRIGHT "Copyright © 2026 Rick Langford (N8SDR) and Lyra contributors. GPL v3 or later."
    MACOSX_BUNDLE_ICON_FILE "LyraGlass.icns"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_SOURCE_DIR}/cmake/MacOSXBundleInfo.plist.in"
    BUILD_RPATH "@executable_path/../Frameworks")

# The DSP library and the CW model, where the engine looks for them, then the signature over all of it.
set(GLASS_STAGE
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:lyra_glass>/_native"
    COMMAND ${CMAKE_COMMAND} "-DSOURCE_DYLIB=${LYRA_WDSP_DYLIB}"
        "-DDEST_DIR=$<TARGET_FILE_DIR:lyra_glass>/_native" -P "${CMAKE_SOURCE_DIR}/cmake/StageWdspDylib.cmake")
if(LYRA_DEEPCW_ONNX)
    set(GLASS_MODELS "$<TARGET_BUNDLE_CONTENT_DIR:lyra_glass>/Resources/models")
    list(APPEND GLASS_STAGE
        COMMAND ${CMAKE_COMMAND} -E make_directory "${GLASS_MODELS}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${LYRA_DEEPCW_ONNX}" "${GLASS_MODELS}/deepcw.onnx"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "${LYRA_DEEPCW_ONNX}.json" "${GLASS_MODELS}/deepcw.onnx.json")
    if(LYRA_DEEPCW_LICENSE)
        list(APPEND GLASS_STAGE
            COMMAND ${CMAKE_COMMAND} -E copy_if_different "${LYRA_DEEPCW_LICENSE}" "${GLASS_MODELS}/deepcw-LICENSE.txt")
    endif()
endif()
if(LYRA_CODESIGN_IDENTITY)
    list(APPEND GLASS_STAGE
        COMMAND codesign --force --deep --sign "${LYRA_CODESIGN_IDENTITY}" "$<TARGET_BUNDLE_DIR:lyra_glass>")
endif()
add_custom_command(TARGET lyra_glass POST_BUILD ${GLASS_STAGE} COMMENT "Finishing Lyra Glass.app" VERBATIM)
# That step runs only when the app is linked, so a new DSP library links it again. Without this, the
# app kept the old library when nothing else had changed. Ninja stops if the file isn't there, so an
# app without the library still builds.
if(EXISTS "${LYRA_WDSP_DYLIB}")
    set_property(TARGET lyra_glass APPEND PROPERTY LINK_DEPENDS "${LYRA_WDSP_DYLIB}")
endif()
