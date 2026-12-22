<div align="center">

# Ngamac

**macOS (Apple Silicon) Symbian OS / N-Gage Emulator — Native Metal Backend & Qt-free SDL2 Frontend**

[English](README.md) | [简体中文](README_zh.md)

[![License: GPL v2+](https://img.shields.io/badge/License-GPL%20v2%2B-blue.svg)](LICENSE)

<img src="screenshots/ngamac_sdl2_macos.png" alt="Ngamac SDL2 on macOS" width="760">

</div>

---

## Overview

**Ngamac** is a macOS-focused fork and extension of [**EKA2L1**](https://github.com/EKA2L1/EKA2L1), written in C++20. It provides a lightweight, **Qt-free SDL2 frontend** (`eka2l1_sdl`) tailored for Apple Silicon macOS and integrates a native **Metal graphics backend** (`graphic_api::metal`) enabled by default on Apple platforms, with OpenGL retained as a runtime fallback.

> **Note:** This repository contains source code only. No Symbian/N-Gage firmware (`SYM.ROM`), prebuilt binaries, or copyrighted game files are included.

## Key Features

- **Native Metal Graphics Backend (macOS Default)**:
  - Enabled by default on Apple platforms via `EKA2L1_ENABLE_METAL=ON` (`EKA2L1_HAS_METAL=1`), linking `Metal.framework`, `QuartzCore.framework`, `glslang`, and `SPIRV-Cross` (`EKA2L1_METAL_HAS_SPIRV_CROSS=1`).
  - **2D & Compositing (Phase 1)**: Supports Symbian/N-Gage 2D rendering (sprites, brushes, masks, lines, polygons), dynamic 2D PSO caching, offscreen bitmap compositing/readback, pixel format unpacking, and the SDL2 overlay UI.
  - **3D & Shader Translation (Phase 2)**: Translates GLES1/GLES2 shaders (`GLSL 100/120/140/300es` → SPIR-V → MSL) via `glslang` + `SPIRV-Cross` with automatic `std140` UBO/struct/array/sampler reflection, 3D `MTLRenderPipelineState` & `MTLDepthStencilState` caching, `draw_array`/`draw_indexed`, and depth/stencil attachments.
  - Supports runtime switching via `--backend <metal|opengl>` in `eka2l1_sdl`, and automatic fallback to OpenGL in the Qt frontend if Metal initialization fails.
- **Qt-free SDL2 Frontend (`eka2l1_sdl`)**:
  - Standalone SDL2 windowing, keyboard & game controller mapping, built-in app launcher menu, and virtual Numpad overlay without Qt dependencies.
  - Native macOS **File** menu bar & keyboard shortcuts for selecting firmware (`SYM.ROM` / `SYS.ROM` / folder with `.rpkg`) and a games directory (multi-game folder, single MMC folder, or `.sis` / `.sisx`), with paths saved automatically.
- **macOS & Apple Silicon Tuning**:
  - Automatic `-mcpu=apple-m1` optimization on native `arm64` macOS builds (`EKA2L1_APPLE_M1_OPT=ON`).
  - Automatic post-build `codesign` with JIT entitlements ([entitlements.plist](src/emu/sdl/entitlements.plist)).
  - Auto-selects `dynarmic` JIT when permitted by the host, falling back to `dyncom` (overrideable with `--cpu`).
  - Uses `cubeb` (CoreAudio) for low-latency audio on macOS, with an SDL2 audio backend for non-Apple targets.
- **Convenient Resource Discovery**:
  - Automatically falls back to the executable's base directory (and parent workspace paths) for `resources/`, `SYM.ROM`, and N-Gage MMC game folders.

## Building (macOS SDL2 Frontend)

Make sure submodules are initialized and dependencies (`cmake`, `ninja`, `sdl2`, `glslang`, `spirv-cross` via Homebrew on macOS) are installed:

```bash
git submodule update --init --recursive
cmake -B build-sdl -G Ninja \
  -DEKA2L1_SDL_FRONTEND=ON \
  -DCMAKE_BUILD_TYPE=Release
cmake --build build-sdl --target eka2l1_sdl
```

Useful CMake flags on macOS:
- `-DEKA2L1_ENABLE_METAL=OFF` — Disable the Metal backend and build with OpenGL only.
- `-DEKA2L1_APPLE_M1_OPT=OFF` — Disable `-mcpu=apple-m1` tuning on `arm64` macOS.

## Usage

```bash
./build-sdl/bin/eka2l1_sdl [options]
```

### CLI Options

| Option | Description |
| :--- | :--- |
| `--data-dir <dir>` | Emulator storage directory |
| `--rom <SYM.ROM>` | Auto-install Symbian/N-Gage ROM if no device is installed |
| `--mmc <folder>` | Mount N-Gage MMC game card folder as drive `E:` |
| `--app <name\|hex_uid>` | Auto-launch app after boot |
| `--cpu <backend>` | CPU backend (`dynarmic` or `dyncom`) |
| `--backend <api>` | Graphics backend (`metal` or `opengl`, defaults to `metal` on macOS) |
| `--fullscreen` | Start in fullscreen mode |
| `--test-seconds <sec>` | Auto-exit after `N` seconds (smoke test) |
| `-h`, `--help` | Show CLI help |

### Default Controls (Keyboard)

| Key | Action |
| :--- | :--- |
| `F1` | Toggle launcher menu overlay |
| `Tab` | Toggle virtual Numpad overlay |
| `F2` | Toggle system apps visibility in menu |
| `⌘O` / `F3` | Select firmware (`SYM.ROM` / `SYS.ROM` / folder) |
| `⇧⌘O` / `F4` | Select games folder (multi-game / MMC / `.sis`) |
| `Arrow Keys` / `Enter` / `Space` | D-Pad & Center OK |
| `Q` / `E` | Left / Right Softkey |
| `Z` / `X` | N-Gage Action A (`5`) / Action B (`7`) |
| `M` / `Backspace` | Symbian Menu / Clear (`C`) |
| `Esc` | Quit emulator |

## Documentation

- [Apple Silicon Optimization Notes](docs/apple_silicon_optimization.md)
- [Metal Backend Design](docs/metal_backend_design.md)

## Credits & License

- Built on [**EKA2L1**](https://github.com/EKA2L1/EKA2L1) by the EKA2L1 Team.
- Licensed under the **GNU General Public License v2.0 or later** ([LICENSE](LICENSE)).
