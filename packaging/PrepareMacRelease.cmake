if(NOT build_config STREQUAL "Release")
    return()
endif()

execute_process(
    COMMAND xcrun dsymutil "${executable}" -o "${app}.dSYM"
    COMMAND_ERROR_IS_FATAL ANY
)
execute_process(
    COMMAND xcrun strip -S -x "${executable}"
    COMMAND_ERROR_IS_FATAL ANY
)
execute_process(
    COMMAND codesign --force --sign - "${app}"
    COMMAND_ERROR_IS_FATAL ANY
)
