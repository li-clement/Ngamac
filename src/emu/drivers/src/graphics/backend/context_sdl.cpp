/*
 * Copyright (c) 2026 EKA2L1 Team.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "context_sdl.h"

#include <common/log.h>
#include <common/platform.h>

namespace eka2l1::drivers::graphics {
    gl_context_sdl::gl_context_sdl(const drivers::window_system_info &system_info, const bool /*stereo*/, const bool core)
        : m_window(reinterpret_cast<SDL_Window *>(system_info.render_window))
        , m_context(nullptr)
        , m_owns_context(true) {
        if (!m_window) {
            LOG_ERROR(DRIVER_GRAPHICS, "gl_context_sdl requires a valid SDL_Window* in render_window");
            return;
        }

        m_backbuffer_width = system_info.surface_width;
        m_backbuffer_height = system_info.surface_height;

        // If the frontend already created a context (passed via display_connection), adopt it.
        if (system_info.display_connection) {
            m_context = reinterpret_cast<SDL_GLContext>(system_info.display_connection);
            m_owns_context = false;
            int profile = 0;
            SDL_GL_GetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, &profile);
            m_opengl_mode = (profile == SDL_GL_CONTEXT_PROFILE_ES) ? mode::opengl_es : mode::opengl;
            return;
        }

#if EKA2L1_PLATFORM(PS5) || defined(EKA2L1_SDL_USE_GLES)
        // Prefer OpenGL ES 3.0 on PS5 (Mesa) / GLES targets.
        SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
        SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
        SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
        m_context = SDL_GL_CreateContext(m_window);
        if (m_context) {
            m_opengl_mode = mode::opengl_es;
            return;
        }
        LOG_WARN(DRIVER_GRAPHICS, "Failed to create SDL GLES 3.0 context: {}", SDL_GetError());
#endif

        // Try Desktop OpenGL Core/Compat contexts (4.6 down to 3.0).
        for (const auto &[major, minor] : s_desktop_opengl_versions) {
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, major);
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, minor);
            SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK,
                core ? SDL_GL_CONTEXT_PROFILE_CORE : SDL_GL_CONTEXT_PROFILE_COMPATIBILITY);
            m_context = SDL_GL_CreateContext(m_window);
            if (m_context) {
                m_opengl_mode = mode::opengl;
                LOG_INFO(DRIVER_GRAPHICS, "Created SDL OpenGL {}.{} context", major, minor);
                return;
            }
        }

        // Fallback to GLES 3.0 if desktop GL failed.
        SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_ES);
        SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3);
        SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 0);
        m_context = SDL_GL_CreateContext(m_window);
        if (m_context) {
            m_opengl_mode = mode::opengl_es;
            LOG_INFO(DRIVER_GRAPHICS, "Created SDL OpenGL ES 3.0 fallback context");
            return;
        }

        LOG_CRITICAL(DRIVER_GRAPHICS, "Failed to create any SDL OpenGL/GLES context: {}", SDL_GetError());
    }

    gl_context_sdl::gl_context_sdl(SDL_Window *window, SDL_GLContext context, mode opengl_mode, bool is_shared)
        : m_window(window)
        , m_context(context)
        , m_owns_context(true) {
        m_opengl_mode = opengl_mode;
        m_is_shared = is_shared;
    }

    gl_context_sdl::~gl_context_sdl() {
        if (m_context) {
            if (SDL_GL_GetCurrentContext() == m_context) {
                SDL_GL_MakeCurrent(m_window, nullptr);
            }
            if (m_owns_context) {
                SDL_GL_DeleteContext(m_context);
            }
            m_context = nullptr;
        }
    }

    bool gl_context_sdl::make_current() {
        if (!m_window || !m_context) {
            return false;
        }
        return SDL_GL_MakeCurrent(m_window, m_context) == 0;
    }

    bool gl_context_sdl::clear_current() {
        if (!m_window) {
            return true;
        }
        return SDL_GL_MakeCurrent(m_window, nullptr) == 0;
    }

    void gl_context_sdl::swap_buffers() {
        if (m_window) {
            SDL_GL_SwapWindow(m_window);
        }
    }

    void gl_context_sdl::update(const std::uint32_t new_width, const std::uint32_t new_height) {
        m_backbuffer_width = new_width;
        m_backbuffer_height = new_height;
    }

    void gl_context_sdl::set_swap_interval(const std::int32_t interval) {
        SDL_GL_SetSwapInterval(interval);
    }

    std::unique_ptr<gl_context> gl_context_sdl::create_shared_context() {
        if (!m_window || !m_context) {
            return nullptr;
        }

        SDL_GL_SetAttribute(SDL_GL_SHARE_WITH_CURRENT_CONTEXT, 1);
        SDL_GLContext shared = SDL_GL_CreateContext(m_window);
        SDL_GL_SetAttribute(SDL_GL_SHARE_WITH_CURRENT_CONTEXT, 0);

        if (!shared) {
            LOG_ERROR(DRIVER_GRAPHICS, "Failed to create shared SDL GL context: {}", SDL_GetError());
            return nullptr;
        }

        return std::make_unique<gl_context_sdl>(m_window, shared, m_opengl_mode, true);
    }
}
