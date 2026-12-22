/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace eka2l1::sdl_frontend {
    struct app_list_entry {
        std::uint32_t uid = 0;
        std::string name;
        bool is_system = false;
        std::string mmc_dir;
        std::string sis_path;
    };

    struct virtual_key_entry {
        const char *label;
        int symbian_scan_code;
    };

    // Lightweight software RGBA canvas (640x360) for controller-friendly TV/PS5 HUD:
    // - Main game launcher menu (Zero external GUI dependencies; works on OpenGL & GLES3)
    // - Compact virtual N-Gage numpad overlay (0-9, *, #, Softkeys, Menu, C)
    class overlay_ui {
    public:
        static constexpr int WIDTH = 640;
        static constexpr int HEIGHT = 360;

        overlay_ui();

        void render_menu(const std::string &device_label,
            const std::string &mmc_label,
            const std::vector<app_list_entry> &apps,
            int selected_index,
            bool show_system_apps,
            bool app_running,
            const std::string &status_message);

        void render_numpad(int cursor_index);

        const std::uint8_t *rgba_data() const {
            return pixels_.data();
        }

        std::size_t rgba_size() const {
            return pixels_.size();
        }

        bool dirty() const {
            return dirty_;
        }

        void clear_dirty() {
            dirty_ = false;
        }

        static const std::vector<virtual_key_entry> &numpad_keys();

    private:
        std::vector<std::uint8_t> pixels_;
        bool dirty_ = true;

        void clear(std::uint32_t rgba);
        void fill_rect(int x, int y, int w, int h, std::uint32_t rgba);
        void draw_rect_outline(int x, int y, int w, int h, std::uint32_t rgba);
        void draw_char(int x, int y, char c, std::uint32_t rgba, int scale = 1);
        void draw_text(int x, int y, const std::string &text, std::uint32_t rgba, int scale = 1, int max_chars = 0);
    };
}
