# CMake toolchain file for PlayStation 5 (Prospero) using ps5-payload-dev/sdk
#
# Usage (Linux / WSL2 with ps5-payload-dev/sdk + pacbrew installed):
#   export PS5_PAYLOAD_SDK=/opt/ps5-payload-sdk
#   cmake -S . -B build-ps5 -G Ninja \
#       -DCMAKE_TOOLCHAIN_FILE=cmake/ps5.toolchain.cmake \
#       -DCMAKE_BUILD_TYPE=RelWithDebInfo
#   cmake --build build-ps5 --target eka2l1_sdl

set(CMAKE_SYSTEM_NAME PS5)
set(CMAKE_SYSTEM_PROCESSOR x86_64)
set(PS5 TRUE)
set(UNIX TRUE)

if (DEFINED ENV{PS5_PAYLOAD_SDK})
    set(PS5_PAYLOAD_SDK "$ENV{PS5_PAYLOAD_SDK}" CACHE PATH "Path to ps5-payload-dev SDK")
elseif (NOT DEFINED PS5_PAYLOAD_SDK)
    set(PS5_PAYLOAD_SDK "/opt/ps5-payload-sdk" CACHE PATH "Path to ps5-payload-dev SDK")
endif()

if (NOT EXISTS "${PS5_PAYLOAD_SDK}/bin/prospero-clang")
    message(FATAL_ERROR
        "PS5 Payload SDK not found at '${PS5_PAYLOAD_SDK}'. "
        "Install https://github.com/ps5-payload-dev/sdk and set PS5_PAYLOAD_SDK.")
endif()

set(CMAKE_C_COMPILER   "${PS5_PAYLOAD_SDK}/bin/prospero-clang")
set(CMAKE_CXX_COMPILER "${PS5_PAYLOAD_SDK}/bin/prospero-clang++")
set(CMAKE_AR           "${PS5_PAYLOAD_SDK}/bin/prospero-ar" CACHE FILEPATH "Archiver")
set(CMAKE_RANLIB       "${PS5_PAYLOAD_SDK}/bin/prospero-ranlib" CACHE FILEPATH "Ranlib")
set(CMAKE_STRIP        "${PS5_PAYLOAD_SDK}/bin/prospero-strip" CACHE FILEPATH "Strip")

set(CMAKE_SYSROOT "${PS5_PAYLOAD_SDK}/target")
set(CMAKE_FIND_ROOT_PATH "${PS5_PAYLOAD_SDK}/target")

set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)

# Ensure CMake try_compile works without host execution
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)

set(ENV{PKG_CONFIG_DIR} "")
set(ENV{PKG_CONFIG_LIBDIR} "${PS5_PAYLOAD_SDK}/target/lib/pkgconfig:${PS5_PAYLOAD_SDK}/target/share/pkgconfig")
set(ENV{PKG_CONFIG_SYSROOT_DIR} "${PS5_PAYLOAD_SDK}/target")

add_compile_definitions(__PS5__=1 EKA2L1_TARGET_PS5=1 EKA2L1_SDL_USE_GLES=1)
