<div align="center">

# Ngamac

**macOS (Apple Silicon) & Qt-free SDL2 Frontend for EKA2L1 — Symbian OS / N-Gage Emulator**

[English](README.md) | [简体中文](README_zh.md)

[![License: GPL v2+](https://img.shields.io/badge/License-GPL%20v2%2B-blue.svg)](LICENSE)

<img src="screenshots/ngamac_sdl2_macos.png" alt="Ngamac SDL2 on macOS" width="760">

</div>

---

## Overview

**Ngamac** is a macOS-focused fork and extension of [**EKA2L1**](https://github.com/EKA2L1/EKA2L1), written in C++20. It introduces a lightweight, **Qt-free SDL2 frontend** (`eka2l1_sdl`) tailored for Apple Silicon macOS (with experimental Metal graphics backend scaffolding and PS5 toolchain scaffolding).

> **Note:** This repository contains source code only. No Symbian/N-Gage firmware (`SYM.ROM`), binaries, or copyrighted game files are included.

## Key Features

- **Qt-free SDL2 Frontend (`eka2l1_sdl`)**: Standalone SDL2 windowing, input handling, and in-app overlay UI without Qt dependencies.
- **macOS & Apple Silicon Tuning**:
  - Automatic `-mcpu=apple-m1` optimization on native `arm64` macOS builds (`EKA2L1_APPLE_M1_OPT=ON`).
  - Automatic post-build `codesign` with JIT entitlements ([entitlements.plist](src/emu/sdl/entitlements.plist)).
  - Auto-selects `dynarmic` JIT when permitted by the host, falling back to `dyncom` (overrideable with `--cpu`).
  - Uses `cubeb` (CoreAudio) for low-latency audio on macOS, with an SDL2 audio backend for non-Apple targets.
- **Convenient Resource Discovery**: Automatically falls back to the executable's base directory for `resources/`, `SYM.ROM`, and MMC game folders.
- **Experimental Backends**: Includes initial Metal graphics backend scaffolding (`src/emu/drivers/*/graphics/backend/metal/`) and PS5 CMake toolchain scaffolding ([cmake/ps5.toolchain.cmake](cmake/ps5.toolchain.cmake)).

## Building (macOS SDL2 Frontend)

Make sure submodules are initialized and dependencies (such as CMake, Ninja, SDL2) are installed:

```bash
git submodule update --init --recursive
cmake -B build-sdl -G Ninja \
  -DEKA2L1_SDL_FRONTEND=ON \
  -DCMAKE_BUILD_TYPE=Release
cmake --build build-sdl --target eka2l1_sdl
```

To disable Apple M1 `-mcpu=apple-m1` tuning on `arm64` macOS, pass `-DEKA2L1_APPLE_M1_OPT=OFF`.

## Usage

```bash
./build-sdl/bin/eka2l1_sdl [options]
```

| Option | Description |
| :--- | :--- |
| `--data-dir <dir>` | Emulator storage directory |
| `--rom <SYM.ROM>` | Auto-install Symbian/N-Gage ROM if no device is installed |
| `--mmc <folder>` | Mount N-Gage MMC game card folder as drive `E:` |
| `--app <name\|hex_uid>` | Auto-launch app after boot |
| `--cpu <backend>` | CPU backend (`dynarmic` or `dyncom`) |
| `--fullscreen` | Start in fullscreen mode |
| `--test-seconds <sec>` | Auto-exit after `N` seconds (smoke test) |
| `-h`, `--help` | Show CLI help |

## Credits & License

- Built on [**EKA2L1**](https://github.com/EKA2L1/EKA2L1) by the EKA2L1 Team.
- Licensed under the **GNU General Public License v2.0 or later** ([LICENSE](LICENSE)).
