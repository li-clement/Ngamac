/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include <common/applauncher.h>
#include <common/cvt.h>
#include <common/log.h>
#include <common/platform.h>
#include <drivers/ui/input_dialog.h>

#include <SDL.h>

namespace eka2l1::common {
    bool launch_browser(const std::string &url) {
        LOG_INFO(FRONTEND_UI, "launch_browser requested for URL: {}", url);
#if !EKA2L1_PLATFORM(PS5)
        return SDL_OpenURL(url.c_str()) == 0;
#else
        return false;
#endif
    }
}

namespace eka2l1::drivers::ui {
    bool open_input_view(const std::u16string &initial_text, const int /*max_len*/,
        input_dialog_complete_callback complete_callback) {
        LOG_INFO(FRONTEND_UI, "SDL input view requested (initial='{}'), returning initial text",
            common::ucs2_to_utf8(initial_text));
        if (complete_callback) {
            complete_callback(initial_text);
        }
        return true;
    }

    void close_input_view() {
    }

    dialog_cancel_callback show_yes_no_dialog(const std::u16string &text,
        const std::u16string &button1_text, const std::u16string &button2_text,
        yes_no_dialog_complete_callback complete_callback) {
        LOG_INFO(FRONTEND_UI, "SDL dialog: '{}' [0='{}', 1='{}'] -> auto-selecting 0",
            common::ucs2_to_utf8(text),
            common::ucs2_to_utf8(button1_text),
            common::ucs2_to_utf8(button2_text));
        if (complete_callback) {
            complete_callback(0);
        }
        return []() {};
    }
}
