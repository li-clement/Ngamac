#!/usr/bin/env bash
set -euo pipefail

# Cross-build EKA2L1 / N-Gage SDL2 frontend for jailbroken PS5 (ELF Payload)
# Prerequisites (Ubuntu / WSL2):
#   1. ps5-payload-dev/sdk installed (export PS5_PAYLOAD_SDK=/opt/ps5-payload-sdk)
#   2. pacbrew packages installed into $PS5_PAYLOAD_SDK/target:
#      ps5-payload-sdl2, ps5-payload-mesa (or equivalent GLES3/EGL provider)
#   3. cmake, ninja-build, git submodules initialized

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build/ps5"
BUILD_TYPE="${EKA2L1_PS5_BUILD_TYPE:-RelWithDebInfo}"

if [ -z "${PS5_PAYLOAD_SDK:-}" ]; then
    export PS5_PAYLOAD_SDK="/opt/ps5-payload-sdk"
fi

cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="${ROOT_DIR}/cmake/ps5.toolchain.cmake" \
    -DCMAKE_BUILD_TYPE="${BUILD_TYPE}"

cmake --build "${BUILD_DIR}" --target eka2l1_sdl --parallel "$(nproc)"

echo ""
echo "Build complete: ${BUILD_DIR}/bin/eka2l1_ps5.elf"
echo "Copy ${BUILD_DIR}/bin/resources, compat, patch, and your SYM.ROM + games into /data/ngage/ on PS5."
