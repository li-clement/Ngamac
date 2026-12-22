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

#include <cstdint>
#include <drivers/graphics/input_desc.h>
#include <vector>

namespace eka2l1::drivers {
    class input_descriptors_metal : public input_descriptors {
        std::vector<input_descriptor> descriptors_;
        void *mtl_vertex_desc_{ nullptr };
        std::uint64_t layout_hash_{ 0 };

        void release_descriptor();

    public:
        input_descriptors_metal() = default;
        ~input_descriptors_metal() override;

        bool modify(drivers::graphics_driver *drv, input_descriptor *descs, const int count) override;

        void *native_descriptor() const {
            return mtl_vertex_desc_;
        }

        const std::vector<input_descriptor> &descriptors() const {
            return descriptors_;
        }

        std::uint64_t layout_hash() const {
            return layout_hash_;
        }
    };
}
