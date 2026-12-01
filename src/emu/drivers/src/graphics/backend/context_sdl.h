/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#pragma once

#include <drivers/graphics/context.h>

#include <SDL.h>

namespace eka2l1::drivers::graphics {
    class gl_context_sdl : public gl_context {
    private:
        SDL_Window *m_window = nullptr;
        SDL_GLContext m_context = nullptr;
        bool m_owns_context = true;

    public:
        explicit gl_context_sdl(const drivers::window_system_info &system_info, const bool stereo, const bool core);
        explicit gl_context_sdl(SDL_Window *window, SDL_GLContext context, mode opengl_mode, bool is_shared);
        ~gl_context_sdl() override;

        bool make_current() override;
        bool clear_current() override;

        void swap_buffers() override;
        void update(const std::uint32_t new_width, const std::uint32_t new_height) override;
        void set_swap_interval(const std::int32_t interval) override;

        bool is_headless() const override {
            return m_window == nullptr;
        }

        std::unique_ptr<gl_context> create_shared_context() override;
    };
}
