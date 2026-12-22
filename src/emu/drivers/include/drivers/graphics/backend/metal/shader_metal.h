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

#include <drivers/graphics/shader.h>

#include <cstdint>
#include <string>
#include <unordered_map>
#include <vector>

namespace eka2l1::drivers {
    // Metal 3D Uniform Buffer 固定绑定槽位（避开 VBO 槽位 0..15）
    static constexpr std::uint32_t METAL_UNIFORM_BUFFER_SLOT = 24;

    class metal_shader_module : public shader_module {
        void *mtl_library_{ nullptr };
        void *mtl_function_{ nullptr };
        shader_module_type type_{ shader_module_type::vertex };

        bool is_native_msl_{ false };
        std::string raw_source_;
        std::string preprocessed_glsl_;

        void release_objects();

    public:
        metal_shader_module() = default;
        ~metal_shader_module() override;

        bool create(graphics_driver *driver, const char *data, const std::size_t size, const shader_module_type type,
            std::string *compile_log = nullptr) override;

        void *native_function() const {
            return mtl_function_;
        }

        shader_module_type type() const {
            return type_;
        }

        bool is_native_msl() const {
            return is_native_msl_;
        }

        const std::string &preprocessed_glsl() const {
            return preprocessed_glsl_;
        }

        const std::string &raw_source() const {
            return raw_source_;
        }
    };

    struct metal_uniform_info {
        std::string name;
        std::int32_t location{ -1 };
        shader_var_type var_type{ shader_var_type::real };
        std::int32_t array_size{ 1 };

        bool is_sampler{ false };
        std::int32_t bound_texture_slot{ 0 };
        std::int32_t vert_tex_binding{ -1 };
        std::int32_t frag_tex_binding{ -1 };

        std::int32_t vert_offset{ -1 };
        std::uint32_t vert_array_stride{ 0 };
        std::uint32_t vert_matrix_stride{ 0 };

        std::int32_t frag_offset{ -1 };
        std::uint32_t frag_array_stride{ 0 };
        std::uint32_t frag_matrix_stride{ 0 };
    };

    struct metal_attrib_info {
        std::string name;
        std::int32_t location{ -1 };
        shader_var_type var_type{ shader_var_type::vec4 };
        std::int32_t array_size{ 1 };
    };

    class metal_shader_program : public shader_program {
        void *vertex_library_{ nullptr };
        void *fragment_library_{ nullptr };
        void *vertex_function_{ nullptr };
        void *fragment_function_{ nullptr };

        std::vector<metal_attrib_info> attributes_;
        std::vector<metal_uniform_info> uniforms_;
        std::unordered_map<std::string, std::int32_t> attrib_name_map_;
        std::unordered_map<std::string, std::int32_t> uniform_name_map_;

        std::vector<std::uint8_t> vert_ub_data_;
        std::vector<std::uint8_t> frag_ub_data_;
        std::vector<std::uint8_t> metadata_blob_;
        std::uint64_t program_id_{ 0 };

        void release_functions();
        void build_metadata_blob();

    public:
        metal_shader_program();
        ~metal_shader_program() override;

        std::uint64_t program_id() const {
            return program_id_;
        }

        bool create(graphics_driver *driver, shader_module *vertex_module, shader_module *fragment_module,
            std::string *link_log = nullptr) override;
        bool use(graphics_driver *driver) override;

        std::optional<int> get_uniform_location(const std::string &name) override;
        std::optional<int> get_attrib_location(const std::string &name) override;
        void *get_metadata() override;

        void set_uniform(const std::int32_t location, const shader_var_type var_type,
            const std::uint8_t *data, const std::size_t byte_size);
        void set_texture_slot(const std::int32_t location, const std::int32_t tex_slot);

        void *vertex_function() const {
            return vertex_function_;
        }

        void *fragment_function() const {
            return fragment_function_;
        }

        const std::vector<std::uint8_t> &vertex_uniform_buffer() const {
            return vert_ub_data_;
        }

        const std::vector<std::uint8_t> &fragment_uniform_buffer() const {
            return frag_ub_data_;
        }

        const std::vector<metal_uniform_info> &uniforms() const {
            return uniforms_;
        }
    };
}
