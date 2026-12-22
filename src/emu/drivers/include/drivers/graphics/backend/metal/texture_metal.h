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

#include <drivers/graphics/texture.h>

namespace eka2l1::drivers {
    class metal_texture : public texture {
        void *mtl_texture_{ nullptr };
        void *mtl_swizzled_texture_{ nullptr };
        void *mtl_sampler_{ nullptr };

        int dimensions_{ 2 };
        vec3 size_{ 0, 0, 0 };
        texture_format internal_format_{ texture_format::none };
        texture_data_type data_type_{ texture_data_type::ubyte };

        filter_option min_filter_{ filter_option::linear };
        filter_option mag_filter_{ filter_option::linear };
        addressing_option addr_s_{ addressing_option::clamp_to_edge };
        addressing_option addr_t_{ addressing_option::clamp_to_edge };
        addressing_option addr_r_{ addressing_option::clamp_to_edge };
        std::uint32_t max_mip_level_{ 1000 };
        float max_anisotropy_{ 1.0f };
        bool sampler_dirty_{ true };

        void release_textures();
        void release_sampler();

    public:
        metal_texture() = default;
        ~metal_texture() override;

        bool create(graphics_driver *driver, const int dim, const int miplvl, const vec3 &size, const texture_format internal_format,
            const texture_format format, const texture_data_type data_type, void *data, const std::size_t data_size,
            const std::size_t pixels_per_line = 0, const std::uint32_t unpack_alignment = 4) override;

        void bind(graphics_driver *driver, const int binding) override;
        void unbind(graphics_driver *driver) override;

        vec2 get_size() const override {
            return vec2(size_.x, size_.y);
        }

        texture_format get_format() const override {
            return internal_format_;
        }

        int get_total_dimensions() const override {
            return dimensions_;
        }

        std::uint64_t driver_handle() override {
            return reinterpret_cast<std::uint64_t>(mtl_swizzled_texture_ ? mtl_swizzled_texture_ : mtl_texture_);
        }

        void set_filter_minmag(const bool min, const filter_option op) override;
        void set_addressing_mode(const addressing_direction dir, const addressing_option op) override;
        void set_channel_swizzle(channel_swizzles swizz) override;
        void generate_mips() override;
        void set_max_mip_level(const std::uint32_t max_mip) override;

        void update_data(graphics_driver *driver, const int mip_lvl, const vec3 &offset, const vec3 &size, const std::size_t byte_width,
            const texture_format data_format, const texture_data_type data_type, const void *data, const std::size_t data_size,
            const std::uint32_t unpack_alignment) override;

        texture_data_type get_data_type() const override {
            return data_type_;
        }

        void *native_texture() const {
            return mtl_swizzled_texture_ ? mtl_swizzled_texture_ : mtl_texture_;
        }

        void set_max_anisotropy(const float max_ani) {
            max_anisotropy_ = max_ani;
            sampler_dirty_ = true;
        }

        void *get_or_create_sampler(graphics_driver *driver);
    };

    class metal_renderbuffer : public renderbuffer {
        void *mtl_texture_{ nullptr };
        vec2 size_{ 0, 0 };
        texture_format format_{ texture_format::none };

    public:
        metal_renderbuffer() = default;
        ~metal_renderbuffer() override;

        bool create(graphics_driver *driver, const vec2 &size, const texture_format format) override;
        void bind(graphics_driver *driver, const int binding) override;
        void unbind(graphics_driver *driver) override;

        vec2 get_size() const override {
            return size_;
        }

        texture_format get_format() const override {
            return format_;
        }

        std::uint64_t driver_handle() override {
            return reinterpret_cast<std::uint64_t>(mtl_texture_);
        }

        void *native_texture() const {
            return mtl_texture_;
        }
    };
}
