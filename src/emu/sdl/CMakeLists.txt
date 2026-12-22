# EKA2L1 standalone Qt-free SDL2 frontend (PC prototype & PS5 target)

set(EKA2L1_SDL_SOURCES
    src/input_dialog_sdl.cpp
    src/macos_menu.h
    src/overlay_ui.h
    src/overlay_ui.cpp
    src/sdl_frontend.h
    src/sdl_frontend.cpp
    src/main.cpp
)

if (APPLE AND NOT EKA2L1_IOS)
    list(APPEND EKA2L1_SDL_SOURCES src/macos_menu.mm)
endif()

add_executable(eka2l1_sdl ${EKA2L1_SDL_SOURCES})

if (APPLE AND NOT EKA2L1_IOS)
    target_link_libraries(eka2l1_sdl PRIVATE "-framework AppKit" "-framework UniformTypeIdentifiers")
endif()

if (EKA2L1_PS5)
    set_target_properties(eka2l1_sdl PROPERTIES
        OUTPUT_NAME eka2l1_ps5
        SUFFIX ".elf")
else()
    set_target_properties(eka2l1_sdl PROPERTIES
        OUTPUT_NAME eka2l1_sdl)
endif()

set_target_properties(eka2l1_sdl PROPERTIES
    ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin"
    RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_BINARY_DIR}/bin"
    RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_BINARY_DIR}/bin"
    RUNTIME_OUTPUT_DIRECTORY_RELWITHDEBINFO "${CMAKE_BINARY_DIR}/bin")

target_include_directories(eka2l1_sdl PRIVATE src)

target_link_libraries(eka2l1_sdl PRIVATE
    common
    config
    cpu
    drivers
    epoc
    epockern
    epocpkg
    epocservs
    SDL2
    yaml-cpp)

if (EKA2L1_ENABLE_SCRIPTING_ABILITY)
    if (APPLE)
        target_link_libraries(eka2l1_sdl PRIVATE -Wl,-force_load,$<TARGET_FILE:scripting>)
    elseif (UNIX AND (CMAKE_CXX_COMPILER_ID MATCHES "Clang|GNU"))
        target_link_libraries(eka2l1_sdl PRIVATE -Wl,--whole-archive $<TARGET_FILE:scripting> -Wl,--no-whole-archive)
    elseif (MSVC)
        target_link_libraries(eka2l1_sdl PRIVATE scripting)
        set_target_properties(eka2l1_sdl PROPERTIES LINK_FLAGS /WHOLEARCHIVE:scripting.lib)
    else()
        target_link_libraries(eka2l1_sdl PRIVATE scripting)
    endif()
endif()

add_dependencies(eka2l1_sdl
    audiooutputrouting
    avkonfep
    ecam
    scdv
    mediaclientaudio
    mediaclientaudiostream
    mediaclientvideo
    vibractrl
    backlightctrl
    postingsurfacefactory
    goommonitor
    ssl
    commdb)

if (EKA2L1_PS5)
    set(EKA2L1_SDL_SHADER_SRC "${PROJECT_SOURCE_DIR}/src/emu/drivers/resources/gles/")
else()
    set(EKA2L1_SDL_SHADER_SRC "${PROJECT_SOURCE_DIR}/src/emu/drivers/resources/gl/")
endif()

add_custom_command(
    TARGET eka2l1_sdl
    POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:eka2l1_sdl>/resources"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:eka2l1_sdl>/resources/upscale"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:eka2l1_sdl>/compat"
    COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:eka2l1_sdl>/patch"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${PROJECT_SOURCE_DIR}/miscs/panic/panic.json" "$<TARGET_FILE_DIR:eka2l1_sdl>"
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${EKA2L1_SDL_SHADER_SRC}" "$<TARGET_FILE_DIR:eka2l1_sdl>/resources/"
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${PROJECT_SOURCE_DIR}/src/emu/drivers/resources/upscale/" "$<TARGET_FILE_DIR:eka2l1_sdl>/resources/upscale/"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${PROJECT_SOURCE_DIR}/src/emu/drivers/resources/defaultbank.hsb" "$<TARGET_FILE_DIR:eka2l1_sdl>/resources/"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${PROJECT_SOURCE_DIR}/src/emu/drivers/resources/defaultbank.sf2" "$<TARGET_FILE_DIR:eka2l1_sdl>/resources/"
    COMMAND ${CMAKE_COMMAND} -E copy_directory "${PROJECT_SOURCE_DIR}/miscs/compat/" "$<TARGET_FILE_DIR:eka2l1_sdl>/compat/"
    COMMAND ${CMAKE_COMMAND} -E copy_if_different "${PROJECT_SOURCE_DIR}/src/external/SDL_GameControllerDB/gamecontrollerdb.txt" "$<TARGET_FILE_DIR:eka2l1_sdl>/resources/"
)

if (WIN32)
    add_custom_command(
        TARGET eka2l1_sdl
        POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${PROJECT_SOURCE_DIR}/src/external/sdl2/Windows/lib/x64/SDL2.dll"
            "$<TARGET_FILE_DIR:eka2l1_sdl>/SDL2.dll"
    )
elseif (APPLE AND NOT EKA2L1_IOS)
    add_custom_command(
        TARGET eka2l1_sdl
        POST_BUILD
        COMMAND codesign --force --sign - --entitlements "${CMAKE_CURRENT_SOURCE_DIR}/entitlements.plist" "$<TARGET_FILE:eka2l1_sdl>"
        COMMENT "Signing eka2l1_sdl with macOS JIT entitlements"
    )
endif()
