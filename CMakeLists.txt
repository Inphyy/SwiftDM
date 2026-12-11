cmake_minimum_required(VERSION 3.21)
project(SwiftDM VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
# 启用 compile_commands.json 生成
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

include(CTest)

file(GLOB_RECURSE swiftdm_core_sources LIST_DIRECTORIES false CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/src/core/*.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/core/*.h"
    "${CMAKE_CURRENT_SOURCE_DIR}/src/core/*.hpp"
)
add_library(SwiftDMCore STATIC ${swiftdm_core_sources})
target_include_directories(SwiftDMCore PUBLIC src/core)

if(BUILD_TESTING)
    file(GLOB_RECURSE swiftdm_core_test_sources LIST_DIRECTORIES false CONFIGURE_DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/core/*.cpp"
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/core/*.h"
        "${CMAKE_CURRENT_SOURCE_DIR}/tests/core/*.hpp"
    )
    add_executable(SwiftDMCoreTests ${swiftdm_core_test_sources})
    set_target_properties(SwiftDMCoreTests PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin/$<CONFIG>"
    )
    target_link_libraries(SwiftDMCoreTests PRIVATE SwiftDMCore)
    add_test(NAME SwiftDMCore COMMAND SwiftDMCoreTests)
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Darwin")
    enable_language(OBJCXX)
    set(CMAKE_OBJCXX_STANDARD 17)
    set(CMAKE_OBJCXX_STANDARD_REQUIRED ON)
    set(CMAKE_OBJCXX_EXTENSIONS OFF)
    add_subdirectory(src/platform/macos)

    set(swiftdm_architectures "${CMAKE_OSX_ARCHITECTURES}")
    if(NOT swiftdm_architectures)
        set(swiftdm_architectures "${CMAKE_SYSTEM_PROCESSOR}")
    endif()
    list(REMOVE_DUPLICATES swiftdm_architectures)
    list(LENGTH swiftdm_architectures swiftdm_architecture_count)
    if(swiftdm_architecture_count GREATER 1)
        set(swiftdm_package_architecture universal)
    else()
        set(swiftdm_package_architecture "${swiftdm_architectures}")
    endif()

    set(CPACK_GENERATOR DragNDrop)
    set(CPACK_PACKAGE_NAME SwiftDM)
    set(CPACK_PACKAGE_VERSION "${PROJECT_VERSION}")
    set(CPACK_PACKAGE_FILE_NAME "SwiftDM-${PROJECT_VERSION}-macOS-${swiftdm_package_architecture}")
    set(CPACK_PACKAGE_DIRECTORY "${CMAKE_BINARY_DIR}")
    set(CPACK_DMG_VOLUME_NAME SwiftDM)
    set(CPACK_DMG_FORMAT UDZO)
    set(CPACK_SWIFTDM_CONFIGURED_BUILD_TYPE "${CMAKE_BUILD_TYPE}")
    set(CPACK_PROJECT_CONFIG_FILE "${PROJECT_SOURCE_DIR}/packaging/MacCPackConfig.cmake")
    include(CPack)
endif()
