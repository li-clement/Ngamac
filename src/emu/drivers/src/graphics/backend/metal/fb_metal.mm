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

#include <drivers/graphics/backend/metal/fb_metal.h>
#include <drivers/graphics/backend/metal/graphics_metal.h>
#include <drivers/graphics/texture.h>

namespace eka2l1::drivers {
    void metal_framebuffer::bind(graphics_driver *driver, const framebuffer_bind_type /*type_bind*/) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        mtl_drv->set_active_framebuffer(this);
    }

    void metal_framebuffer::unbind(graphics_driver *driver) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        mtl_drv->set_active_framebuffer(nullptr);
    }

    bool metal_framebuffer::set_draw_buffer(const std::int32_t attachment_id) {
        return is_attachment_id_valid(attachment_id);
    }

    bool metal_framebuffer::set_read_buffer(const std::int32_t attachment_id) {
        return is_attachment_id_valid(attachment_id);
    }

    bool metal_framebuffer::set_depth_stencil_buffer(drawable *depth, drawable *stencil,
        const int /*depth_face_index*/, const int /*stencil_face_index*/) {
        depth_buffer = depth;
        stencil_buffer = stencil;
        return true;
    }

    std::int32_t metal_framebuffer::set_color_buffer(drawable *tex, const int /*face_index*/, const std::int32_t position) {
        if (position < 0) {
            color_buffers.push_back(tex);
            return static_cast<std::int32_t>(color_buffers.size() - 1);
        }

        if (static_cast<std::size_t>(position) >= color_buffers.size()) {
            color_buffers.resize(static_cast<std::size_t>(position) + 1, nullptr);
        }

        color_buffers[position] = tex;
        return position;
    }

    bool metal_framebuffer::blit(const eka2l1::rect & /*source_rect*/, const eka2l1::rect & /*dest_rect*/,
        const std::uint32_t /*flags*/, const filter_option /*copy_filter*/) {
        // Phase 1 暂未启用离屏 Blit
        return false;
    }
}
