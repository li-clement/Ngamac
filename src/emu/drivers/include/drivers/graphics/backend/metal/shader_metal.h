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
#include <string>

namespace eka2l1::drivers {
    class metal_shader_module : public shader_module {
        void *mtl_library_{ nullptr };
        void *mtl_function_{ nullptr };
        shader_module_type type_{ shader_module_type::vertex };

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
    };

    class metal_shader_program : public shader_program {
        void *vertex_function_{ nullptr };
        void *fragment_function_{ nullptr };

        void release_functions();

    public:
        metal_shader_program() = default;
        ~metal_shader_program() override;

        bool create(graphics_driver *driver, shader_module *vertex_module, shader_module *fragment_module,
            std::string *link_log = nullptr) override;
        bool use(graphics_driver *driver) override;

        std::optional<int> get_uniform_location(const std::string &name) override;
        std::optional<int> get_attrib_location(const std::string &name) override;

        void *vertex_function() const {
            return vertex_function_;
        }

        void *fragment_function() const {
            return fragment_function_;
        }
    };
}
