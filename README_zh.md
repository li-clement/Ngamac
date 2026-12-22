<div align="center">

# Ngamac

**基于 EKA2L1 的 macOS (Apple Silicon) 无 Qt SDL2 前端 — Symbian OS / N-Gage 模拟器**

[English](README.md) | [简体中文](README_zh.md)

[![License: GPL v2+](https://img.shields.io/badge/License-GPL%20v2%2B-blue.svg)](LICENSE)

<img src="screenshots/ngamac_sdl2_macos.png" alt="Ngamac macOS 运行截图" width="760">

</div>

---

## 项目简介

**Ngamac** 是基于 [**EKA2L1**](https://github.com/EKA2L1/EKA2L1) 的 macOS 适配与增强分支（C++20），提供了轻量级、**不依赖 Qt 的独立 SDL2 前端**（`eka2l1_sdl`），针对 Apple Silicon macOS 进行了构建与运行优化，并包含实验性的 Metal 图形后端与 PS5 工具链脚手架代码。

> **声明：** 本仓库仅包含源代码，不包含任何 Symbian / N-Gage 固件（`SYM.ROM`）、预编译二进制文件或受版权保护的游戏文件。

## 主要特性

- **无 Qt 的独立 SDL2 前端（`eka2l1_sdl`）**：集成窗口管理、手柄/键盘输入与内置 Overlay UI，无需安装 Qt。
- **macOS 与 Apple Silicon 优化**：
  - 原生 `arm64` macOS 构建默认开启 `-mcpu=apple-m1` 优化（`EKA2L1_APPLE_M1_OPT=ON`）。
  - 构建完成后自动使用 [entitlements.plist](src/emu/sdl/entitlements.plist) 进行 JIT 权限签名（`codesign`）。
  - 运行时自动检测宿主 JIT 权限，优先使用 `dynarmic`，不可用时回退到 `dyncom`（可通过 `--cpu` 手动指定）。
  - macOS 下默认使用 `cubeb`（CoreAudio）音频后端，非 Apple 平台提供 SDL2 音频后端。
- **自动路径回退**：自动在可执行文件所在目录查找 `resources/`、`SYM.ROM` 与 MMC 游戏卡目录。
- **实验性后端脚手架**：包含 Metal 图形后端基础实现（位于 `src/emu/drivers/*/graphics/backend/metal/`）以及 PS5 CMake 工具链配置（[cmake/ps5.toolchain.cmake](cmake/ps5.toolchain.cmake)）。

## 编译指南（macOS SDL2 前端）

请先初始化子模块并确保已安装 CMake、Ninja、SDL2 等基础依赖：

```bash
git submodule update --init --recursive
cmake -B build-sdl -G Ninja \
  -DEKA2L1_SDL_FRONTEND=ON \
  -DCMAKE_BUILD_TYPE=Release
cmake --build build-sdl --target eka2l1_sdl
```

如需在 `arm64` macOS 上关闭 `-mcpu=apple-m1` 优化，可添加 `-DEKA2L1_APPLE_M1_OPT=OFF`。

## 运行与参数说明

```bash
./build-sdl/bin/eka2l1_sdl [选项]
```

| 参数 | 说明 |
| :--- | :--- |
| `--data-dir <dir>` | 指定模拟器数据存储目录 |
| `--rom <SYM.ROM>` | 当尚未安装设备时自动导入 Symbian/N-Gage ROM |
| `--mmc <folder>` | 将 N-Gage MMC 游戏卡目录挂载为 `E:` 盘 |
| `--app <name\|hex_uid>` | 启动后自动运行指定应用/游戏 |
| `--cpu <backend>` | 指定 CPU 后端（`dynarmic` 或 `dyncom`） |
| `--fullscreen` | 全屏模式启动 |
| `--test-seconds <sec>` | 运行 `N` 秒后自动退出（冒烟测试） |
| `-h`, `--help` | 显示命令行帮助 |

## 致谢与开源协议

- 基于 EKA2L1 团队的开源项目 [**EKA2L1**](https://github.com/EKA2L1/EKA2L1) 构建。
- 本项目遵循 **GNU General Public License v2.0 or later** 协议开源，详见 [LICENSE](LICENSE)。
