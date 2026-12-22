/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "overlay_ui.h"

#include <services/window/keys.h>

#include <algorithm>
#include <cctype>
#include <cstring>

namespace eka2l1::sdl_frontend {
    namespace {
        // Minimal 5x7 uppercase/ASCII bitmap font for crisp, dependency-free TV HUD rendering.
        // Each character has 7 rows, 5 LSB bits per row (bit 4 = leftmost pixel).
        static const std::uint8_t *glyph_for_char(char ch) {
            static constexpr std::uint8_t SPACE[7] = { 0, 0, 0, 0, 0, 0, 0 };
            static constexpr std::uint8_t UNKNOWN[7] = { 0x1F, 0x11, 0x11, 0x11, 0x11, 0x11, 0x1F };
            static constexpr std::uint8_t DIGITS[10][7] = {
                { 0x0E, 0x11, 0x13, 0x15, 0x19, 0x11, 0x0E }, // 0
                { 0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E }, // 1
                { 0x0E, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1F }, // 2
                { 0x1E, 0x01, 0x01, 0x0E, 0x01, 0x01, 0x1E }, // 3
                { 0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02 }, // 4
                { 0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E }, // 5
                { 0x06, 0x08, 0x10, 0x1E, 0x11, 0x11, 0x0E }, // 6
                { 0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08 }, // 7
                { 0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E }, // 8
                { 0x0E, 0x11, 0x11, 0x0F, 0x01, 0x02, 0x0C }, // 9
            };
            static constexpr std::uint8_t LETTERS[26][7] = {
                { 0x0E, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 }, // A
                { 0x1E, 0x11, 0x11, 0x1E, 0x11, 0x11, 0x1E }, // B
                { 0x0E, 0x11, 0x10, 0x10, 0x10, 0x11, 0x0E }, // C
                { 0x1C, 0x12, 0x11, 0x11, 0x11, 0x12, 0x1C }, // D
                { 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x1F }, // E
                { 0x1F, 0x10, 0x10, 0x1E, 0x10, 0x10, 0x10 }, // F
                { 0x0E, 0x11, 0x10, 0x17, 0x11, 0x11, 0x0F }, // G
                { 0x11, 0x11, 0x11, 0x1F, 0x11, 0x11, 0x11 }, // H
                { 0x0E, 0x04, 0x04, 0x04, 0x04, 0x04, 0x0E }, // I
                { 0x07, 0x02, 0x02, 0x02, 0x12, 0x12, 0x0C }, // J
                { 0x11, 0x12, 0x14, 0x18, 0x14, 0x12, 0x11 }, // K
                { 0x10, 0x10, 0x10, 0x10, 0x10, 0x10, 0x1F }, // L
                { 0x11, 0x1B, 0x15, 0x15, 0x11, 0x11, 0x11 }, // M
                { 0x11, 0x19, 0x15, 0x13, 0x11, 0x11, 0x11 }, // N
                { 0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E }, // O
                { 0x1E, 0x11, 0x11, 0x1E, 0x10, 0x10, 0x10 }, // P
                { 0x0E, 0x11, 0x11, 0x11, 0x15, 0x12, 0x0D }, // Q
                { 0x1E, 0x11, 0x11, 0x1E, 0x14, 0x12, 0x11 }, // R
                { 0x0F, 0x10, 0x10, 0x0E, 0x01, 0x01, 0x1E }, // S
                { 0x1F, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 }, // T
                { 0x11, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E }, // U
                { 0x11, 0x11, 0x11, 0x11, 0x11, 0x0A, 0x04 }, // V
                { 0x11, 0x11, 0x11, 0x15, 0x15, 0x1B, 0x11 }, // W
                { 0x11, 0x11, 0x0A, 0x04, 0x0A, 0x11, 0x11 }, // X
                { 0x11, 0x11, 0x0A, 0x04, 0x04, 0x04, 0x04 }, // Y
                { 0x1F, 0x01, 0x02, 0x04, 0x08, 0x10, 0x1F }, // Z
            };
            static constexpr std::uint8_t COLON[7] = { 0x00, 0x04, 0x04, 0x00, 0x04, 0x04, 0x00 };
            static constexpr std::uint8_t DASH[7] = { 0x00, 0x00, 0x00, 0x1F, 0x00, 0x00, 0x00 };
            static constexpr std::uint8_t DOT[7] = { 0x00, 0x00, 0x00, 0x00, 0x00, 0x0C, 0x0C };
            static constexpr std::uint8_t SLASH[7] = { 0x01, 0x02, 0x02, 0x04, 0x08, 0x08, 0x10 };
            static constexpr std::uint8_t LBRACK[7] = { 0x0E, 0x08, 0x08, 0x08, 0x08, 0x08, 0x0E };
            static constexpr std::uint8_t RBRACK[7] = { 0x0E, 0x02, 0x02, 0x02, 0x02, 0x02, 0x0E };
            static constexpr std::uint8_t LPAREN[7] = { 0x02, 0x04, 0x08, 0x08, 0x08, 0x04, 0x02 };
            static constexpr std::uint8_t RPAREN[7] = { 0x08, 0x04, 0x02, 0x02, 0x02, 0x04, 0x08 };
            static constexpr std::uint8_t STAR[7] = { 0x00, 0x15, 0x0E, 0x1F, 0x0E, 0x15, 0x00 };
            static constexpr std::uint8_t HASH[7] = { 0x0A, 0x0A, 0x1F, 0x0A, 0x1F, 0x0A, 0x0A };
            static constexpr std::uint8_t PLUS[7] = { 0x00, 0x04, 0x04, 0x1F, 0x04, 0x04, 0x00 };
            static constexpr std::uint8_t PIPE[7] = { 0x04, 0x04, 0x04, 0x04, 0x04, 0x04, 0x04 };
            static constexpr std::uint8_t GT[7] = { 0x10, 0x08, 0x04, 0x02, 0x04, 0x08, 0x10 };
            static constexpr std::uint8_t LT[7] = { 0x02, 0x04, 0x08, 0x10, 0x08, 0x04, 0x02 };
            static constexpr std::uint8_t UNDERSCORE[7] = { 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F };
            static constexpr std::uint8_t COMMA[7] = { 0x00, 0x00, 0x00, 0x00, 0x04, 0x04, 0x08 };
            static constexpr std::uint8_t EXCL[7] = { 0x04, 0x04, 0x04, 0x04, 0x04, 0x00, 0x04 };

            if (ch == ' ') return SPACE;
            if (ch >= '0' && ch <= '9') return DIGITS[ch - '0'];
            const unsigned char uch = static_cast<unsigned char>(ch);
            const char up = static_cast<char>(std::toupper(uch));
            if (up >= 'A' && up <= 'Z') return LETTERS[up - 'A'];

            switch (ch) {
            case ':': return COLON;
            case '-': return DASH;
            case '.': return DOT;
            case '/': case '\\': return SLASH;
            case '[': return LBRACK;
            case ']': return RBRACK;
            case '(': return LPAREN;
            case ')': return RPAREN;
            case '*': return STAR;
            case '#': return HASH;
            case '+': return PLUS;
            case '|': return PIPE;
            case '>': return GT;
            case '<': return LT;
            case '_': return UNDERSCORE;
            case ',': return COMMA;
            case '!': return EXCL;
            default: return UNKNOWN;
            }
        }
    }

    overlay_ui::overlay_ui()
        : pixels_(static_cast<std::size_t>(WIDTH) * HEIGHT * 4, 0) {
    }

    const std::vector<virtual_key_entry> &overlay_ui::numpad_keys() {
        static const std::vector<virtual_key_entry> keys = {
            { "1", '1' },
            { "2", '2' },
            { "3", '3' },
            { "LSK", epoc::std_key_device_0 },
            { "4", '4' },
            { "5", '5' },
            { "6", '6' },
            { "RSK", epoc::std_key_device_1 },
            { "7", '7' },
            { "8", '8' },
            { "9", '9' },
            { "MENU", epoc::std_key_application_0 },
            { "*", epoc::std_key_nkp_asterisk },
            { "0", '0' },
            { "#", epoc::std_key_hash },
            { "CLR", epoc::std_key_backspace },
        };
        return keys;
    }

    void overlay_ui::clear(std::uint32_t rgba) {
        const std::uint8_t r = static_cast<std::uint8_t>((rgba >> 24) & 0xFF);
        const std::uint8_t g = static_cast<std::uint8_t>((rgba >> 16) & 0xFF);
        const std::uint8_t b = static_cast<std::uint8_t>((rgba >> 8) & 0xFF);
        const std::uint8_t a = static_cast<std::uint8_t>(rgba & 0xFF);

        for (std::size_t i = 0; i < pixels_.size(); i += 4) {
            pixels_[i + 0] = r;
            pixels_[i + 1] = g;
            pixels_[i + 2] = b;
            pixels_[i + 3] = a;
        }
        dirty_ = true;
    }

    void overlay_ui::fill_rect(int x, int y, int w, int h, std::uint32_t rgba) {
        const int x0 = std::max(0, x);
        const int y0 = std::max(0, y);
        const int x1 = std::min(WIDTH, x + w);
        const int y1 = std::min(HEIGHT, y + h);
        if (x0 >= x1 || y0 >= y1) {
            return;
        }

        const std::uint8_t r = static_cast<std::uint8_t>((rgba >> 24) & 0xFF);
        const std::uint8_t g = static_cast<std::uint8_t>((rgba >> 16) & 0xFF);
        const std::uint8_t b = static_cast<std::uint8_t>((rgba >> 8) & 0xFF);
        const std::uint8_t a = static_cast<std::uint8_t>(rgba & 0xFF);

        for (int py = y0; py < y1; ++py) {
            std::uint8_t *row = pixels_.data() + (static_cast<std::size_t>(py) * WIDTH + x0) * 4;
            for (int px = x0; px < x1; ++px) {
                row[0] = r;
                row[1] = g;
                row[2] = b;
                row[3] = a;
                row += 4;
            }
        }
        dirty_ = true;
    }

    void overlay_ui::draw_rect_outline(int x, int y, int w, int h, std::uint32_t rgba) {
        fill_rect(x, y, w, 2, rgba);
        fill_rect(x, y + h - 2, w, 2, rgba);
        fill_rect(x, y, 2, h, rgba);
        fill_rect(x + w - 2, y, 2, h, rgba);
    }

    void overlay_ui::draw_char(int x, int y, char c, std::uint32_t rgba, int scale) {
        const std::uint8_t *glyph = glyph_for_char(c);
        for (int row = 0; row < 7; ++row) {
            const std::uint8_t bits = glyph[row];
            for (int col = 0; col < 5; ++col) {
                if ((bits & (1U << (4 - col))) != 0) {
                    fill_rect(x + col * scale, y + row * scale, scale, scale, rgba);
                }
            }
        }
    }

    void overlay_ui::draw_text(int x, int y, const std::string &text, std::uint32_t rgba, int scale, int max_chars) {
        const int step = 6 * scale;
        int count = 0;
        for (char c : text) {
            if (max_chars > 0 && count >= max_chars) {
                break;
            }
            draw_char(x + count * step, y, c, rgba, scale);
            ++count;
        }
    }

    void overlay_ui::render_menu(const std::string &device_label,
        const std::string &mmc_label,
        const std::vector<app_list_entry> &apps,
        int selected_index,
        bool show_system_apps,
        bool app_running,
        const std::string &status_message) {
        clear(0x0B101CEE);

        // Header bar
        fill_rect(0, 0, WIDTH, 44, 0x162447FF);
        fill_rect(0, 44, WIDTH, 2, 0x38BDF8FF);
        draw_text(16, 12, "NGAGE / EKA2L1 SDL", 0xF8FAFCFF, 2);
        draw_text(430, 16, "PS5-READY EDITION", 0x38BDF8FF, 1);

        // Firmware & Games directory info bar
        fill_rect(16, 54, WIDTH - 32, 38, 0x111827F0);
        draw_rect_outline(16, 54, WIDTH - 32, 38, 0x334155FF);
        draw_text(26, 62, "FIRMWARE: " + device_label, 0xE2E8F0FF, 1, 90);
        draw_text(26, 76, "GAMES:    " + mmc_label, 0x94A3B8FF, 1, 90);

        // Game list frame
        fill_rect(16, 100, WIDTH - 32, 198, 0x0F172AF0);
        draw_rect_outline(16, 100, WIDTH - 32, 198, 0x334155FF);

        const int max_visible = 9;
        const int total = static_cast<int>(apps.size());
        int start = 0;
        if (selected_index >= max_visible) {
            start = selected_index - max_visible + 1;
        }
        start = std::clamp(start, 0, std::max(0, total - max_visible));

        if (apps.empty()) {
            draw_text(32, 136, "NO GAMES LISTED YET.", 0xFBBF24FF, 1);
            draw_text(32, 158, "1. SELECT FIRMWARE     (FILE MENU / CMD+O / F3)", 0xCBD5E1FF, 1);
            draw_text(32, 178, "2. SELECT GAMES FOLDER (FILE MENU / SHIFT+CMD+O / F4)", 0xCBD5E1FF, 1);
        } else {
            for (int row = 0; row < max_visible && (start + row) < total; ++row) {
                const int idx = start + row;
                const auto &entry = apps[static_cast<std::size_t>(idx)];
                const int ry = 108 + row * 20;
                const bool is_sel = (idx == selected_index);
                if (is_sel) {
                    fill_rect(22, ry - 2, WIDTH - 44, 18, 0x1D4ED8FF);
                }

                std::string line = std::string(is_sel ? "> " : "  ") + entry.name;
                if (entry.is_system) {
                    line += " (SYS)";
                } else if (!entry.sis_path.empty()) {
                    line += " [SIS]";
                }
                draw_text(28, ry + 3, line, is_sel ? 0xFFFFFFFF : 0xCBD5E1FF, 1, 92);
            }
        }

        // Status & Controls footer
        fill_rect(16, 304, WIDTH - 32, 46, 0x111827F0);
        draw_rect_outline(16, 304, WIDTH - 32, 46, 0x334155FF);
        if (!status_message.empty()) {
            draw_text(26, 312, status_message, 0x38BDF8FF, 1, 92);
        } else {
            draw_text(26, 312, app_running ? "GAME RUNNING - PRESS F1 / R3 TO RESUME" : "UP/DOWN: SELECT GAME  |  ENTER: PLAY", 0x94A3B8FF, 1, 92);
        }

        std::string controls = "F3:FIRMWARE | F4:GAMES DIR | ENTER:PLAY | F1:GAME | TAB:NUMPAD";
        if (show_system_apps) {
            controls += " | F2:SYS=ON";
        }
        draw_text(26, 330, controls, 0xE2E8F0FF, 1, 94);
    }

    void overlay_ui::render_numpad(int cursor_index) {
        clear(0x00000000);

        // Compact floating virtual keypad in bottom-right corner
        const int panel_w = 240;
        const int panel_h = 196;
        const int px = WIDTH - panel_w - 16;
        const int py = HEIGHT - panel_h - 16;

        fill_rect(px, py, panel_w, panel_h, 0x0F172AE8);
        draw_rect_outline(px, py, panel_w, panel_h, 0x38BDF8FF);
        draw_text(px + 10, py + 8, "VIRTUAL KEYPAD (X:PRESS)", 0x38BDF8FF, 1);

        const auto &keys = numpad_keys();
        const int cols = 4;
        const int cell_w = 52;
        const int cell_h = 34;
        for (int i = 0; i < static_cast<int>(keys.size()); ++i) {
            const int r = i / cols;
            const int c = i % cols;
            const int kx = px + 10 + c * (cell_w + 4);
            const int ky = py + 28 + r * (cell_h + 6);
            const bool sel = (i == cursor_index);
            fill_rect(kx, ky, cell_w, cell_h, sel ? 0x2563EBFF : 0x1E293BFF);
            draw_rect_outline(kx, ky, cell_w, cell_h, sel ? 0x93C5FDFF : 0x475569FF);
            draw_text(kx + 8, ky + 13, keys[static_cast<std::size_t>(i)].label, 0xFFFFFFFF, 1, 6);
        }
    }
}
