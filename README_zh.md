<div align="center">

# Ngamac

**面向 macOS (Apple Silicon) 的 Symbian OS / N-Gage 模拟器 — 原生 Metal 后端与无 Qt SDL2 前端**

[English](README.md) | [简体中文](README_zh.md)

[![License: GPL v2+](https://img.shields.io/badge/License-GPL%20v2%2B-blue.svg)](LICENSE)

<img src="screenshots/ngamac_sdl2_macos.png" alt="Ngamac macOS 运行截图" width="760">

</div>

---

## 项目简介

**Ngamac** 是基于 [**EKA2L1**](https://github.com/EKA2L1/EKA2L1) 的 macOS 适配与增强分支（C++20）。项目提供了轻量级、**不依赖 Qt 的独立 SDL2 前端**（`eka2l1_sdl`），并在 Apple 平台上默认接入了原生 **Metal 图形后端**（`graphic_api::metal`），同时保留 OpenGL 作为运行时回退选项。

> **声明：** 本仓库仅包含源代码，不包含任何 Symbian / N-Gage 固件（`SYM.ROM`）、预编译二进制文件或受版权保护的游戏文件。

## 主要特性

- **原生 Metal 图形后端（macOS 默认启用）**：
  - 在 Apple 平台上默认通过 `EKA2L1_ENABLE_METAL=ON`（定义 `EKA2L1_HAS_METAL=1`）启用，自动链接 `Metal.framework`、`QuartzCore.framework` 以及 `glslang` / `SPIRV-Cross`（`EKA2L1_METAL_HAS_SPIRV_CROSS=1`）。
  - **2D 与合成（Phase 1）**：支持 Symbian/N-Gage 2D 渲染（精灵、画刷、遮罩、线条与多边形）、动态 2D PSO 缓存、离屏位图合成与回读、源像素格式解包以及 SDL2 菜单叠加层。
  - **3D 与着色器转译（Phase 2）**：基于 `glslang` + `SPIRV-Cross` 将 GLES1/GLES2 着色器（`GLSL 100/120/140/300es` → SPIR-V → MSL）自动转译与反射（含 `std140` UBO、结构体/数组 uniform 与采样器槽位映射），支持 3D `MTLRenderPipelineState` / `MTLDepthStencilState` 缓存、`draw_array` / `draw_indexed` 及深度/模板附件。
  - 支持在 `eka2l1_sdl` 中通过 `--backend <metal|opengl>` 手动切换后端进行对照排查；Qt 前端在 Metal 初始化失败时自动回退 OpenGL。
- **无 Qt 的独立 SDL2 前端（`eka2l1_sdl`）**：
  - 集成窗口管理、键盘与手柄映射、内置应用启动器菜单以及虚拟数字键盘（Numpad Overlay），无需安装 Qt。
  - 提供 macOS 原生顶部「文件」菜单栏及快捷键，支持运行时直接选择并导入 `SYM.ROM` / `SYS.ROM`、`RPKG` / `SIS` / `SISX` 安装包与 MMC 游戏卡目录。
- **macOS 与 Apple Silicon 优化**：
  - 原生 `arm64` macOS 构建默认开启 `-mcpu=apple-m1` 优化（`EKA2L1_APPLE_M1_OPT=ON`）。
  - 构建完成后自动使用 [entitlements.plist](src/emu/sdl/entitlements.plist) 进行 JIT 权限签名（`codesign`）。
  - 运行时自动检测宿主 JIT 权限，优先使用 `dynarmic`，不可用时回退到 `dyncom`（可通过 `--cpu` 手动指定）。
  - macOS 下默认使用 `cubeb`（CoreAudio）低延迟音频后端，非 Apple 平台提供 SDL2 音频后端。
- **自动路径发现**：
  - 自动在当前目录、可执行文件所在目录及上级目录查找 `resources/`、`SYM.ROM` 与 N-Gage MMC 游戏卡目录。

## 编译指南（macOS SDL2 前端）

请先初始化子模块并确保已安装基础依赖（macOS 可通过 Homebrew 安装 `cmake`、`ninja`、`sdl2`、`glslang`、`spirv-cross`）：

```bash
git submodule update --init --recursive
cmake -B build-sdl -G Ninja \
  -DEKA2L1_SDL_FRONTEND=ON \
  -DCMAKE_BUILD_TYPE=Release
cmake --build build-sdl --target eka2l1_sdl
```

常用 CMake 可选参数：
- `-DEKA2L1_ENABLE_METAL=OFF` — 关闭 Metal 后端，仅使用 OpenGL 构建。
- `-DEKA2L1_APPLE_M1_OPT=OFF` — 在 `arm64` macOS 上关闭 `-mcpu=apple-m1` 编译优化。

## 运行与参数说明

```bash
./build-sdl/bin/eka2l1_sdl [选项]
```

### 命令行参数

| 参数 | 说明 |
| :--- | :--- |
| `--data-dir <dir>` | 指定模拟器数据存储目录 |
| `--rom <SYM.ROM>` | 当尚未安装设备时自动导入 Symbian/N-Gage ROM |
| `--mmc <folder>` | 将 N-Gage MMC 游戏卡目录挂载为 `E:` 盘 |
| `--app <name\|hex_uid>` | 启动后自动运行指定应用/游戏 |
| `--cpu <backend>` | 指定 CPU 后端（`dynarmic` 或 `dyncom`） |
| `--backend <api>` | 指定图形后端（`metal` 或 `opengl`，macOS 默认 `metal`） |
| `--fullscreen` | 全屏模式启动 |
| `--test-seconds <sec>` | 运行 `N` 秒后自动退出（冒烟测试） |
| `-h`, `--help` | 显示命令行帮助 |

### 默认键盘操作

| 按键 | 功能 |
| :--- | :--- |
| `F1` | 打开/关闭启动器菜单叠加层 |
| `Tab` | 打开/关闭虚拟数字键盘叠加层 |
| `F2` | 在菜单中切换显示系统应用 |
| `⌘O` / `F3` | 选择 ROM 文件（`SYM.ROM` / `SYS.ROM`） |
| `⌘I` / `F4` | 选择 `SYS` / `RPKG` / `SIS` / `SISX` 文件 |
| `⇧⌘O` / `F5` | 选择 MMC 游戏卡目录（挂载为 `E:` 盘） |
| `方向键` / `Enter` / `Space` | 十字方向键与确认键 |
| `Q` / `E` | 左软键 / 右软键 |
| `Z` / `X` | N-Gage 动作键 A（`5`）/ 动作键 B（`7`） |
| `M` / `Backspace` | Symbian 菜单键 / 清除键（`C`） |
| `Esc` | 退出模拟器 |

## 相关文档

- [Apple Silicon 优化说明](docs/apple_silicon_optimization.md)
- [Metal 后端设计文档](docs/metal_backend_design.md)

## 致谢与开源协议

- 基于 EKA2L1 团队的开源项目 [**EKA2L1**](https://github.com/EKA2L1/EKA2L1) 构建。
- 本项目遵循 **GNU General Public License v2.0 or later** 协议开源，详见 [LICENSE](LICENSE)。
