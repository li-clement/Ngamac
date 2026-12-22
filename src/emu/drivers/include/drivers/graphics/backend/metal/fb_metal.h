/*
 * Copyright (c) 2026 EKA2L1 Team.
 *
 * This file is part of EKA2L1 project.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <http://www.gnu.org/licenses/>.
 */

#pragma once

#include <drivers/graphics/fb.h>

namespace eka2l1::drivers {
    class metal_framebuffer : public framebuffer {
    public:
        metal_framebuffer(const std::vector<drawable *> &color_buffer_list, const std::vector<int> & /*face_indices*/,
            drawable *depth_buffer, drawable *stencil_buffer, const int /*depth_face_index*/, const int /*stencil_face_index*/)
            : framebuffer(color_buffer_list, depth_buffer, stencil_buffer) {
        }

        ~metal_framebuffer() override = default;

        void bind(graphics_driver *driver, const framebuffer_bind_type type_bind) override;
        void unbind(graphics_driver *driver) override;

        bool set_draw_buffer(const std::int32_t attachment_id) override;
        bool set_read_buffer(const std::int32_t attachment_id) override;

        bool set_depth_stencil_buffer(drawable *depth, drawable *stencil,
            const int depth_face_index, const int stencil_face_index) override;

        std::int32_t set_color_buffer(drawable *tex, const int face_index, const std::int32_t position = -1) override;
        bool remove_color_buffer(const std::int32_t position) override;

        bool read(const texture_format type, const texture_data_type dest_format, const eka2l1::point &pos,
            const eka2l1::object_size &size, std::uint8_t *buffer_ptr) override;

        bool blit(const eka2l1::rect &source_rect, const eka2l1::rect &dest_rect, const std::uint32_t flags,
            const filter_option copy_filter) override;

        const std::vector<drawable *> &get_color_buffers() const {
            return color_buffers;
        }

        drawable *get_depth_buffer() const {
            return depth_buffer;
        }

        drawable *get_stencil_buffer() const {
            return stencil_buffer;
        }
    };
}
