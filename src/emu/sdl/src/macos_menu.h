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
        open_rom,
        open_sys_or_sis,
        open_mmc_folder
    };

#if defined(__APPLE__) && !defined(EKA2L1_IOS)
    // 在 macOS 顶部菜单栏注册“文件”菜单（选择 ROM / SYS / SIS / MMC）
    void install_macos_file_menu(std::function<void(menu_action)> on_action);
    void uninstall_macos_file_menu();

    // 弹出原生文件/文件夹选择对话框
    std::string show_open_rom_dialog();
    std::string show_open_sys_or_sis_dialog();
    std::string show_open_mmc_folder_dialog();
#else
    inline void install_macos_file_menu(std::function<void(menu_action)>) {}
    inline void uninstall_macos_file_menu() {}
    inline std::string show_open_rom_dialog() { return {}; }
    inline std::string show_open_sys_or_sis_dialog() { return {}; }
    inline std::string show_open_mmc_folder_dialog() { return {}; }
#endif
}
