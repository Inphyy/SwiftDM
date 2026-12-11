find_library(SWIFTDM_APPKIT AppKit REQUIRED)
find_library(SWIFTDM_FOUNDATION Foundation REQUIRED)
find_library(SWIFTDM_CFNETWORK CFNetwork REQUIRED)
find_library(SWIFTDM_NETWORK Network REQUIRED)
find_library(SWIFTDM_SECURITY Security REQUIRED)
find_library(SWIFTDM_SERVICE_MANAGEMENT ServiceManagement REQUIRED)

file(GLOB_RECURSE swiftdm_transfer_sources LIST_DIRECTORIES false CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/transfer/*.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/transfer/*.mm"
    "${CMAKE_CURRENT_SOURCE_DIR}/transfer/*.h"
    "${CMAKE_CURRENT_SOURCE_DIR}/transfer/*.hpp"
)
add_library(SwiftDMMacTransfer STATIC ${swiftdm_transfer_sources})
target_include_directories(SwiftDMMacTransfer PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/transfer")
target_link_libraries(SwiftDMMacTransfer PUBLIC SwiftDMCore "${SWIFTDM_FOUNDATION}"
    "${SWIFTDM_CFNETWORK}" "${SWIFTDM_NETWORK}" "${SWIFTDM_SECURITY}"
)

file(GLOB_RECURSE swiftdm_app_sources LIST_DIRECTORIES false CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/app/*.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/app/*.mm"
    "${CMAKE_CURRENT_SOURCE_DIR}/app/*.h"
    "${CMAKE_CURRENT_SOURCE_DIR}/app/*.hpp"
)
set(swiftdm_app_icon "${PROJECT_SOURCE_DIR}/res/app/SwiftDM.icns")
get_filename_component(swiftdm_app_icon_name "${swiftdm_app_icon}" NAME)
set(swiftdm_app_resources
    "${swiftdm_app_icon}"
    "${PROJECT_SOURCE_DIR}/res/app/SwiftDMStatus.png"
    "${PROJECT_SOURCE_DIR}/res/app/SwiftDMStatus@2x.png"
)
set_source_files_properties(${swiftdm_app_resources} PROPERTIES MACOSX_PACKAGE_LOCATION Resources)
add_executable(SwiftDM MACOSX_BUNDLE ${swiftdm_app_sources} ${swiftdm_app_resources})
target_link_libraries(SwiftDM PRIVATE SwiftDMMacTransfer "${SWIFTDM_APPKIT}" "${SWIFTDM_SERVICE_MANAGEMENT}")

set(swiftdm_objcxx_sources ${swiftdm_transfer_sources} ${swiftdm_app_sources})
list(FILTER swiftdm_objcxx_sources INCLUDE REGEX "\\.mm$")
set_source_files_properties(${swiftdm_objcxx_sources}
    PROPERTIES COMPILE_OPTIONS -fobjc-arc
)

set_target_properties(SwiftDM PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin/$<CONFIG>"
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
    MACOSX_BUNDLE_ICON_FILE "${swiftdm_app_icon_name}"
    MACOSX_BUNDLE_GUI_IDENTIFIER com.github.inphyy.swiftdm
    MACOSX_BUNDLE_BUNDLE_NAME "Swift Download Manager"
    MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
    LINK_DEPENDS "${swiftdm_app_resources}"
    XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER com.github.inphyy.swiftdm
)

include(CheckIPOSupported)
check_ipo_supported(RESULT swiftdm_ipo_supported OUTPUT swiftdm_ipo_diagnostic LANGUAGES CXX)
if(NOT swiftdm_ipo_supported)
    message(STATUS "SwiftDM Release link-time optimization unavailable: ${swiftdm_ipo_diagnostic}")
elseif(NOT CMAKE_GENERATOR STREQUAL "Xcode" AND CMAKE_OBJCXX_COMPILER_ID STREQUAL "AppleClang")
    # CMake's CXX IPO flags do not cover standalone Objective-C++ sources.
    set_property(SOURCE ${swiftdm_objcxx_sources} APPEND PROPERTY
        COMPILE_OPTIONS "$<$<CONFIG:Release>:-flto=thin>"
    )
    set(swiftdm_lto_objects "${CMAKE_CURRENT_BINARY_DIR}/SwiftDMLTO")
    file(MAKE_DIRECTORY "${swiftdm_lto_objects}")
    target_link_options(SwiftDM PRIVATE "$<$<CONFIG:Release>:LINKER:-object_path_lto,${swiftdm_lto_objects}>")
endif()
foreach(target IN ITEMS SwiftDMCore SwiftDMMacTransfer SwiftDM)
    target_compile_options(${target} PRIVATE "$<$<CONFIG:Release>:-Oz;-g>")
    if(swiftdm_ipo_supported)
        set_property(TARGET ${target} PROPERTY INTERPROCEDURAL_OPTIMIZATION_RELEASE ON)
    endif()
endforeach()
target_link_options(SwiftDM PRIVATE "$<$<CONFIG:Release>:LINKER:-dead_strip>")
add_custom_command(TARGET SwiftDM POST_BUILD
    COMMAND "${CMAKE_COMMAND}" -E rm -rf "$<TARGET_BUNDLE_DIR:SwiftDM>/Contents/Resources/Toolbar"
    COMMAND "${CMAKE_COMMAND}"
        "-Dbuild_config=$<CONFIG>"
        "-Dapp=$<TARGET_BUNDLE_DIR:SwiftDM>"
        "-Dexecutable=$<TARGET_FILE:SwiftDM>"
        -P "${PROJECT_SOURCE_DIR}/packaging/PrepareMacRelease.cmake"
    VERBATIM
)

if(BUILD_TESTING)
    find_package(Python3 REQUIRED COMPONENTS Interpreter)
    file(GLOB_RECURSE swiftdm_mac_test_sources LIST_DIRECTORIES false CONFIGURE_DEPENDS
        "${PROJECT_SOURCE_DIR}/tests/macos/*.cpp"
        "${PROJECT_SOURCE_DIR}/tests/macos/*.mm"
        "${PROJECT_SOURCE_DIR}/tests/macos/*.h"
        "${PROJECT_SOURCE_DIR}/tests/macos/*.hpp"
    )
    add_executable(SwiftDMTransferTestDriver MACOSX_BUNDLE ${swiftdm_mac_test_sources})
    target_link_libraries(SwiftDMTransferTestDriver PRIVATE SwiftDMMacTransfer)
    set(swiftdm_mac_test_objcxx_sources ${swiftdm_mac_test_sources})
    list(FILTER swiftdm_mac_test_objcxx_sources INCLUDE REGEX "\\.mm$")
    set_source_files_properties(${swiftdm_mac_test_objcxx_sources} PROPERTIES COMPILE_OPTIONS -fobjc-arc)
    set_target_properties(SwiftDMTransferTestDriver PROPERTIES
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
        MACOSX_BUNDLE_GUI_IDENTIFIER com.github.inphyy.swiftdm.tests
        MACOSX_BUNDLE_BUNDLE_NAME SwiftDMTransferTestDriver
        MACOSX_BUNDLE_BUNDLE_VERSION "${PROJECT_VERSION}"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "${PROJECT_VERSION}"
        XCODE_ATTRIBUTE_PRODUCT_BUNDLE_IDENTIFIER com.github.inphyy.swiftdm.tests
    )
    file(GLOB swiftdm_mac_test_scripts LIST_DIRECTORIES false CONFIGURE_DEPENDS
        "${PROJECT_SOURCE_DIR}/tests/macos/test_*.py"
    )
    foreach(script IN LISTS swiftdm_mac_test_scripts)
        get_filename_component(test_name "${script}" NAME_WE)
        string(REGEX REPLACE "^test_" "" test_name "${test_name}")
        add_test(NAME "${test_name}"
            COMMAND "${Python3_EXECUTABLE}" "${script}" "$<TARGET_FILE:SwiftDMTransferTestDriver>"
        )
        set_tests_properties("${test_name}" PROPERTIES TIMEOUT 90)
    endforeach()
endif()

install(TARGETS SwiftDM BUNDLE DESTINATION .)
