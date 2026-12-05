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

namespace eka2l1::drivers {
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

        MTLVertexDescriptor *vdesc = [[MTLVertexDescriptor alloc] init];
        for (int i = 0; i < count; i++) {
            const auto &d = descs[i];
            const int comp_count = d.format & 0b1111;
            const data_format dform = static_cast<data_format>((d.format >> 4) & 0b11111111);

            vdesc.attributes[d.location].format = data_format_to_mtl_vertex_format(comp_count, dform, d.is_normalized());
            vdesc.attributes[d.location].offset = static_cast<NSUInteger>(d.offset);
            vdesc.attributes[d.location].bufferIndex = static_cast<NSUInteger>(d.buffer_slot);

            vdesc.layouts[d.buffer_slot].stride = static_cast<NSUInteger>(d.stride);
            vdesc.layouts[d.buffer_slot].stepFunction = d.is_per_instance() ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex;
            vdesc.layouts[d.buffer_slot].stepRate = 1;
        }

        mtl_vertex_desc_ = (void *)vdesc;
        return true;
    }
}
