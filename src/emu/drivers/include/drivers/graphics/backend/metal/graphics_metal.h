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
#include <drivers/graphics/backend/metal/buffer_metal.h>
#include <drivers/graphics/backend/metal/fb_metal.h>
#include <drivers/graphics/backend/metal/input_desc_metal.h>
#include <drivers/graphics/backend/metal/shader_metal.h>
#include <drivers/graphics/backend/metal/texture_metal.h>

#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>

namespace eka2l1::drivers {
    class metal_graphics_driver : public shared_graphics_driver {
        static constexpr std::size_t MAX_VBO_SLOTS = 16;
        static constexpr std::size_t MAX_TEXTURE_SLOTS = 16;

        eka2l1::request_queue<command_list> list_queue_;

        void *mtl_device_{ nullptr };
        void *mtl_command_queue_{ nullptr };
        void *mtl_layer_{ nullptr };
        void *frame_semaphore_{ nullptr };
        void *builtin_library_{ nullptr };

        void *current_command_buffer_{ nullptr };
        void *current_drawable_{ nullptr };
        void *current_render_encoder_{ nullptr };

        std::unordered_map<std::uint64_t, void *> pso_cache_;
        std::unordered_map<std::uint64_t, void *> pso_3d_cache_;
        std::unordered_map<std::uint64_t, void *> dss_cache_;
        void *default_sampler_{ nullptr };
        void *dummy_white_texture_{ nullptr };
        void *sprite_ibo_{ nullptr };
        void *brush_vbo_{ nullptr };

        metal_framebuffer *active_framebuffer_{ nullptr };
        metal_shader_program *active_program_{ nullptr };
        input_descriptors_metal *active_input_descriptors_{ nullptr };
        metal_buffer *active_index_buffer_{ nullptr };
        std::array<metal_buffer *, MAX_VBO_SLOTS> vbo_slots_{};
        std::array<metal_texture *, MAX_TEXTURE_SLOTS> bound_textures_{};

        std::atomic_bool should_stop_{ false };
        std::atomic_bool surface_update_needed_{ false };
        void *new_surface_{ nullptr };
        eka2l1::vec2 new_surface_size_{ -1, -1 };

        std::uint32_t max_texture_size_{ 4096 };
        std::string active_upscale_shader_{ "Default" };

        struct stencil_face_state {
            condition_func func{ condition_func::always };
            std::int32_t ref{ 0 };
            std::uint32_t read_mask{ 0xFF };
            std::uint32_t write_mask{ 0xFF };
            stencil_action sfail{ stencil_action::keep };
            stencil_action dpfail{ stencil_action::keep };
            stencil_action dppass{ stencil_action::keep };
        };

        struct render_state {
            bool blend_enabled{ false };
            bool scissor_enabled{ false };
            blend_equation blend_eq_rgb{ blend_equation::add };
            blend_equation blend_eq_alpha{ blend_equation::add };
            blend_factor blend_src_rgb{ blend_factor::frag_out_alpha };
            blend_factor blend_dst_rgb{ blend_factor::one_minus_frag_out_alpha };
            blend_factor blend_src_alpha{ blend_factor::one };
            blend_factor blend_dst_alpha{ blend_factor::one_minus_frag_out_alpha };
            float blend_color[4]{ 0.0f, 0.0f, 0.0f, 0.0f };
            std::uint8_t color_mask{ 0xF };
            eka2l1::rect scissor_rect{};
            eka2l1::rect viewport_rect{};
            bool viewport_valid{ false };

            // 3D 光栅化与深度/模板状态
            bool depth_test_enabled{ false };
            bool depth_write_enabled{ true };
            condition_func depth_func{ condition_func::less };
            bool cull_enabled{ false };
            rendering_face cull_face{ rendering_face::back };
            rendering_face_determine_rule front_face{ rendering_face_determine_rule::vertices_counter_clockwise };
            bool polygon_offset_enabled{ false };
            float depth_bias_constant{ 0.0f };
            float depth_bias_slope{ 0.0f };
            float depth_bias_clamp{ 0.0f };
            float depth_range_min{ 0.0f };
            float depth_range_max{ 1.0f };

            bool stencil_test_enabled{ false };
            stencil_face_state stencil_front{};
            stencil_face_state stencil_back{};
        };

        render_state state_{};
        render_state backup_state_{};

        float point_size_{ 1.0f };
        pen_style line_style_{ pen_style_solid };

        bool pending_clear_color_{ false };
        bool pending_clear_depth_{ false };
        bool pending_clear_stencil_{ false };
        float clear_color_[4]{ 0.0f, 0.0f, 0.0f, 1.0f };
        double clear_depth_{ 1.0 };
        std::uint32_t clear_stencil_{ 0 };

        enum class builtin_shader_kind : std::uint8_t {
            sprite = 0,
            brush = 1,
            mask = 2,
            pen = 3
        };

        void do_init();
        void attach_layer_to_surface(void *surface);
        bool ensure_command_buffer();
        bool ensure_render_encoder();
        void end_render_encoder();
        void flush_and_wait();
        void apply_viewport_and_scissor();

        std::uint32_t active_color_pixel_format() const;
        std::uint32_t active_depth_pixel_format() const;
        std::uint32_t active_stencil_pixel_format() const;

        void *get_or_create_2d_pso(builtin_shader_kind kind, std::uint32_t color_pixel_format,
            std::uint32_t depth_pixel_format, std::uint32_t stencil_pixel_format);
        void *get_or_create_3d_pso();
        void *get_or_create_depth_stencil_state(bool has_depth, bool has_stencil);
        bool prepare_3d_draw();

        void clear(command &cmd);
        void draw_bitmap(command &cmd);
        void draw_rectangle(command &cmd);
        void draw_line(command &cmd);
        void draw_polygon(command &cmd);
        void draw_indexed(command &cmd);
        void draw_array(command &cmd);
        void set_uniform(command &cmd);
        void set_texture_for_shader(command &cmd);
        void bind_vertex_buffers(command &cmd);
        void bind_index_buffer(command &cmd);
        void bind_input_descriptor(command &cmd);
        void clip_rect(command &cmd);
        void clip_region(command &cmd);
        void set_viewport_cmd(command &cmd);
        void set_feature(command &cmd);
        void blend_formula(command &cmd);
        void set_blend_colour(command &cmd);
        void set_color_mask(command &cmd);
        void set_cull_face(command &cmd);
        void set_front_face_rule(command &cmd);
        void set_depth_func(command &cmd);
        void set_depth_mask(command &cmd);
        void set_depth_bias(command &cmd);
        void set_depth_range(command &cmd);
        void set_stencil_action(command &cmd);
        void set_stencil_pass_condition(command &cmd);
        void set_stencil_mask(command &cmd);
        void set_texture_anisotrophy(command &cmd);
        void set_point_size(command &cmd);
        void set_pen_style(command &cmd);
        void save_state();
        void restore_state();
        void bind_framebuffer(command &cmd);
        void read_framebuffer(command &cmd);
        void copy_framebuffer_to_texture(command &cmd);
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
        void set_bound_texture(const int slot, metal_texture *tex);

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
