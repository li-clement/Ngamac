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

#include <drivers/graphics/backend/metal/buffer_metal.h>
#include <drivers/graphics/backend/metal/graphics_metal.h>

#import <Metal/Metal.h>
#include <cstring>

namespace eka2l1::drivers {
    metal_buffer::~metal_buffer() {
        if (mtl_buffer_) {
            id<MTLBuffer> buf = (id<MTLBuffer>)mtl_buffer_;
            [buf release];
            mtl_buffer_ = nullptr;
        }
    }

    void metal_buffer::bind(graphics_driver * /*driver*/) {
        // Metal 在命令编码器提交绘制时绑定缓冲区
    }

    void metal_buffer::unbind(graphics_driver * /*driver*/) {
    }

    bool metal_buffer::create(graphics_driver *driver, const void *data, const std::size_t initial_size, const buffer_upload_hint /*use_hint*/) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
        if (!device) {
            return false;
        }

        if (mtl_buffer_) {
            [(id<MTLBuffer>)mtl_buffer_ release];
            mtl_buffer_ = nullptr;
        }

        const std::size_t alloc_size = initial_size > 0 ? initial_size : 16;

        // Apple Silicon 统一内存架构下优先使用 Shared 模式实现零拷贝写入
        id<MTLBuffer> buf = data
            ? [device newBufferWithBytes:data length:alloc_size options:MTLResourceStorageModeShared]
            : [device newBufferWithLength:alloc_size options:MTLResourceStorageModeShared];

        if (!buf) {
            return false;
        }

        mtl_buffer_ = (void *)buf;
        size_ = initial_size;
        return true;
    }

    void metal_buffer::update_data(graphics_driver *driver, const void *data, const std::size_t offset, const std::size_t size) {
        if (!data || size == 0) {
            return;
        }

        if (!mtl_buffer_ || offset + size > size_) {
            if (!mtl_buffer_ && offset == 0) {
                create(driver, data, size, buffer_upload_dynamic);
                return;
            }

            if (offset + size > size_) {
                auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
                id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
                if (!device) {
                    return;
                }

                const std::size_t new_size = offset + size;
                id<MTLBuffer> new_buf = [device newBufferWithLength:new_size options:MTLResourceStorageModeShared];
                if (!new_buf) {
                    return;
                }

                if (mtl_buffer_ && size_ > 0) {
                    std::memcpy([new_buf contents], [(id<MTLBuffer>)mtl_buffer_ contents], size_);
                }
                if (mtl_buffer_) {
                    [(id<MTLBuffer>)mtl_buffer_ release];
                }
                mtl_buffer_ = (void *)new_buf;
                size_ = new_size;
            }
        }

        id<MTLBuffer> buf = (id<MTLBuffer>)mtl_buffer_;
        std::memcpy(static_cast<std::uint8_t *>([buf contents]) + offset, data, size);
    }
}
