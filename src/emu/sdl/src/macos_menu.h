/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <functional>
#include <string>

namespace eka2l1::sdl_frontend {
    enum class menu_action {
        none = 0,
        open_firmware,
        open_games_folder
    };

#if defined(__APPLE__) && !defined(EKA2L1_IOS)
    // 在 macOS 顶部菜单栏注册简洁的“文件”菜单（选择固件 / 选择游戏目录）
    void install_macos_file_menu(std::function<void(menu_action)> on_action);
    void uninstall_macos_file_menu();

    // 弹出原生文件/文件夹选择对话框
    std::string show_open_firmware_dialog();
    std::string show_open_games_folder_dialog();
#else
    inline void install_macos_file_menu(std::function<void(menu_action)>) {}
    inline void uninstall_macos_file_menu() {}
    inline std::string show_open_firmware_dialog() { return {}; }
    inline std::string show_open_games_folder_dialog() { return {}; }
#endif
}
