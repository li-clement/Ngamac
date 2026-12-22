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

#include <drivers/graphics/backend/metal/common_metal.h>
#include <drivers/graphics/backend/metal/input_desc_metal.h>

#import <Metal/Metal.h>

#include <algorithm>

namespace eka2l1::drivers {
    static std::uint32_t data_format_component_size(const data_format dform) {
        switch (dform) {
        case data_format::byte:
        case data_format::sbyte:
            return 1;
        case data_format::word:
        case data_format::sword:
            return 2;
        case data_format::sfloat:
        case data_format::uint:
        case data_format::sint:
        case data_format::fixed:
            return 4;
        default:
            return 4;
        }
    }

    input_descriptors_metal::~input_descriptors_metal() {
        release_descriptor();
    }

    void input_descriptors_metal::release_descriptor() {
        if (mtl_vertex_desc_) {
            [(MTLVertexDescriptor *)mtl_vertex_desc_ release];
            mtl_vertex_desc_ = nullptr;
        }
    }

    bool input_descriptors_metal::modify(drivers::graphics_driver * /*drv*/, input_descriptor *descs, const int count) {
        if (count < 0 || (count > 0 && !descs)) {
            return false;
        }

        release_descriptor();
        descriptors_.assign(descs, descs + count);

        // FNV-1a 64-bit hash of layout for 3D PSO caching
        std::uint64_t h = 14695981039346656037ULL;
        auto mix = [&](std::uint64_t v) {
            h ^= v;
            h *= 1099511628211ULL;
        };

        MTLVertexDescriptor *vdesc = [[MTLVertexDescriptor alloc] init];
        for (int i = 0; i < count; i++) {
            const auto &d = descs[i];
            if (d.location < 0 || d.location >= 31 || d.buffer_slot < 0 || d.buffer_slot >= 16) {
                continue;
            }

            const int comp_count = std::clamp(static_cast<int>(d.format & 0b1111), 1, 4);
            const data_format dform = static_cast<data_format>((d.format >> 4) & 0b11111111);
            const std::uint32_t packed_stride = static_cast<std::uint32_t>(comp_count) * data_format_component_size(dform);
            const std::uint32_t effective_stride = (d.stride > 0) ? static_cast<std::uint32_t>(d.stride) : packed_stride;

            MTLVertexFormat fmt = data_format_to_mtl_vertex_format(comp_count, dform, d.is_normalized());
            vdesc.attributes[d.location].format = fmt;
            vdesc.attributes[d.location].offset = static_cast<NSUInteger>(d.offset);
            vdesc.attributes[d.location].bufferIndex = static_cast<NSUInteger>(d.buffer_slot);

            // 若同一槽位被多个属性共享，保留最大步长（Metal 要求 stride > 0）
            const NSUInteger cur_stride = vdesc.layouts[d.buffer_slot].stride;
            if (static_cast<NSUInteger>(effective_stride) > cur_stride) {
                vdesc.layouts[d.buffer_slot].stride = static_cast<NSUInteger>(effective_stride);
            }
            vdesc.layouts[d.buffer_slot].stepFunction = d.is_per_instance() ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex;
            vdesc.layouts[d.buffer_slot].stepRate = 1;

            mix(static_cast<std::uint64_t>(d.location));
            mix(static_cast<std::uint64_t>(fmt));
            mix(static_cast<std::uint64_t>(d.offset));
            mix(static_cast<std::uint64_t>(d.buffer_slot));
            mix(static_cast<std::uint64_t>(effective_stride));
            mix(d.is_per_instance() ? 1ULL : 0ULL);
        }

        mtl_vertex_desc_ = (void *)vdesc;
        layout_hash_ = h;
        return true;
    }
}
