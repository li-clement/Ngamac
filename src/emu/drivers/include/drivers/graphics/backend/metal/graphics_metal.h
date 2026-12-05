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

#include <common/queue.h>
#include <common/vecx.h>
#include <drivers/graphics/backend/graphics_driver_shared.h>
#include <drivers/graphics/backend/metal/fb_metal.h>
#include <drivers/graphics/backend/metal/input_desc_metal.h>
#include <drivers/graphics/backend/metal/shader_metal.h>

#include <atomic>
#include <memory>
#include <string>
#include <unordered_map>

namespace eka2l1::drivers {
    class metal_graphics_driver : public shared_graphics_driver {
        eka2l1::request_queue<command_list> list_queue_;

        void *mtl_device_{ nullptr };
        void *mtl_command_queue_{ nullptr };
        void *mtl_layer_{ nullptr };
        void *frame_semaphore_{ nullptr };

        void *current_command_buffer_{ nullptr };
        void *current_drawable_{ nullptr };
        void *current_render_encoder_{ nullptr };

        void *sprite_pso_bgra_{ nullptr };
        void *sprite_pso_rgba_{ nullptr };
        void *brush_pso_bgra_{ nullptr };
        void *brush_pso_rgba_{ nullptr };
        void *mask_pso_bgra_{ nullptr };
        void *mask_pso_rgba_{ nullptr };
        void *default_sampler_{ nullptr };
        void *sprite_ibo_{ nullptr };
        void *brush_vbo_{ nullptr };

        std::unique_ptr<metal_shader_program> sprite_program_;
        std::unique_ptr<metal_shader_program> brush_program_;
        std::unique_ptr<metal_shader_program> mask_program_;

        metal_framebuffer *active_framebuffer_{ nullptr };
        metal_shader_program *active_program_{ nullptr };
        input_descriptors_metal *active_input_descriptors_{ nullptr };

        std::atomic_bool should_stop_{ false };
        std::atomic_bool surface_update_needed_{ false };
        void *new_surface_{ nullptr };
        eka2l1::vec2 new_surface_size_{ -1, -1 };

        std::uint32_t max_texture_size_{ 4096 };
        std::string active_upscale_shader_{ "Default" };

        // 当前渲染状态
        bool blend_enabled_{ true };
        bool scissor_enabled_{ false };
        eka2l1::rect scissor_rect_{};
        eka2l1::rect viewport_rect_{};
        bool viewport_valid_{ false };

        bool pending_clear_{ false };
        float clear_color_[4]{ 0.0f, 0.0f, 0.0f, 1.0f };
        double clear_depth_{ 1.0 };
        std::uint32_t clear_stencil_{ 0 };

        void do_init();
        void attach_layer_to_surface(void *surface);
        bool ensure_command_buffer();
        bool ensure_render_encoder();
        void end_render_encoder();
        void apply_viewport_and_scissor();

        void clear(command &cmd);
        void draw_bitmap(command &cmd);
        void draw_rectangle(command &cmd);
        void clip_rect(command &cmd);
        void clip_region(command &cmd);
        void set_viewport_cmd(command &cmd);
        void set_feature(command &cmd);
        void bind_framebuffer(command &cmd);
        void display(command &cmd);

    public:
        explicit metal_graphics_driver(const window_system_info &info);
        ~metal_graphics_driver() override;

        void *native_device() const {
            return mtl_device_;
        }

        void set_active_framebuffer(metal_framebuffer *fb);
        void set_active_program(metal_shader_program *prog) {
            active_program_ = prog;
        }

        void set_viewport(const eka2l1::rect &viewport) override;
        void submit_command_list(command_list &cmd_list) override;

        void run() override;
        void abort() override;
        void dispatch(command &cmd) override;
        void bind_swapchain_framebuf() override;
        void update_surface(void *new_surface) override;
        void update_surface_size(const eka2l1::vec2 &size) override;
        void wait_for(int *status) override;
        void set_upscale_shader(const std::string &name) override;
        std::string get_active_upscale_shader() const override;

        bool support_extension(const graphics_driver_extension ext) override;
        bool query_extension_value(const graphics_driver_extension_query query, void *data_ptr) override;

        std::uint32_t max_texture_size() const override {
            return max_texture_size_;
        }

        bool aborted() const override {
            return should_stop_.load();
        }
    };
}
