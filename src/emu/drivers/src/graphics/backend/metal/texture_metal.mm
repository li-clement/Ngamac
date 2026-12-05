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
#include <drivers/graphics/backend/metal/graphics_metal.h>
#include <drivers/graphics/backend/metal/texture_metal.h>

#import <Metal/Metal.h>
#include <algorithm>

namespace eka2l1::drivers {
    static std::size_t bytes_per_pixel_for_mtl_format(MTLPixelFormat fmt) {
        switch (fmt) {
        case MTLPixelFormatR8Unorm:
        case MTLPixelFormatStencil8:
            return 1;
        case MTLPixelFormatRG8Unorm:
        case MTLPixelFormatDepth16Unorm:
            return 2;
        case MTLPixelFormatDepth32Float:
            return 4;
        case MTLPixelFormatDepth32Float_Stencil8:
            return 8;
        default:
            return 4;
        }
    }

    static bool is_depth_or_stencil_format(const texture_format fmt) {
        return fmt == texture_format::depth16 || fmt == texture_format::depth_component
            || fmt == texture_format::stencil8 || fmt == texture_format::depth_stencil
            || fmt == texture_format::depth24_stencil8;
    }

    metal_texture::~metal_texture() {
        release_textures();
        release_sampler();
    }

    void metal_texture::release_textures() {
        if (mtl_swizzled_texture_) {
            [(id<MTLTexture>)mtl_swizzled_texture_ release];
            mtl_swizzled_texture_ = nullptr;
        }
        if (mtl_texture_) {
            [(id<MTLTexture>)mtl_texture_ release];
            mtl_texture_ = nullptr;
        }
    }

    void metal_texture::release_sampler() {
        if (mtl_sampler_) {
            [(id<MTLSamplerState>)mtl_sampler_ release];
            mtl_sampler_ = nullptr;
        }
    }

    bool metal_texture::create(graphics_driver *driver, const int dim, const int miplvl, const vec3 &size,
        const texture_format internal_format, const texture_format format, const texture_data_type data_type,
        void *data, const std::size_t data_size, const std::size_t pixels_per_line, const std::uint32_t unpack_alignment) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
        if (!device || size.x <= 0 || size.y <= 0) {
            return false;
        }

        release_textures();

        dimensions_ = dim;
        size_ = size;
        internal_format_ = internal_format;
        data_type_ = data_type;

        MTLPixelFormat mtl_fmt = texture_format_to_mtl_pixel_format(internal_format, data_type);

        MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
        desc.pixelFormat = mtl_fmt;
        desc.width = static_cast<NSUInteger>(size.x);
        desc.height = static_cast<NSUInteger>(size.y);
        desc.depth = (dim == 3 && size.z > 0) ? static_cast<NSUInteger>(size.z) : 1;
        desc.textureType = (dim == 3) ? MTLTextureType3D : MTLTextureType2D;
        desc.mipmapLevelCount = 1;

        if (is_depth_or_stencil_format(internal_format)) {
            desc.storageMode = MTLStorageModePrivate;
            desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        } else {
            // Apple Silicon 统一内存下使用 Shared 模式可直接写入，无需 Staging 拷贝
            desc.storageMode = [device hasUnifiedMemory] ? MTLStorageModeShared : MTLStorageModeManaged;
            desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        }

        id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
        [desc release];

        if (!tex) {
            return false;
        }

        mtl_texture_ = (void *)tex;

        if (data && !is_depth_or_stencil_format(internal_format)) {
            update_data(driver, miplvl, vec3(0, 0, 0), size, pixels_per_line, format, data_type, data, data_size, unpack_alignment);
        }

        return true;
    }

    void metal_texture::update_data(graphics_driver * /*driver*/, const int mip_lvl, const vec3 &offset, const vec3 &size,
        const std::size_t byte_width, const texture_format /*data_format*/, const texture_data_type /*data_type*/,
        const void *data, const std::size_t /*data_size*/, const std::uint32_t unpack_alignment) {
        if (!mtl_texture_ || !data || size.x <= 0 || size.y <= 0) {
            return;
        }

        id<MTLTexture> tex = (id<MTLTexture>)mtl_texture_;
        const std::size_t bpp = bytes_per_pixel_for_mtl_format(tex.pixelFormat);
        const std::size_t row_pixels = (byte_width != 0) ? byte_width : static_cast<std::size_t>(size.x);
        const std::size_t align = (unpack_alignment > 0) ? static_cast<std::size_t>(unpack_alignment) : 1;
        const std::size_t bytes_per_row = ((row_pixels * bpp) + align - 1) & ~(align - 1);

        MTLRegion region = MTLRegionMake2D(
            static_cast<NSUInteger>(offset.x),
            static_cast<NSUInteger>(offset.y),
            static_cast<NSUInteger>(size.x),
            static_cast<NSUInteger>(size.y));

        [tex replaceRegion:region
               mipmapLevel:static_cast<NSUInteger>(mip_lvl)
                 withBytes:data
               bytesPerRow:static_cast<NSUInteger>(bytes_per_row)];
    }

    void metal_texture::bind(graphics_driver * /*driver*/, const int /*binding*/) {
    }

    void metal_texture::unbind(graphics_driver * /*driver*/) {
    }

    void metal_texture::set_filter_minmag(const bool min, const filter_option op) {
        if (min) {
            min_filter_ = op;
        } else {
            mag_filter_ = op;
        }
        sampler_dirty_ = true;
    }

    void metal_texture::set_addressing_mode(const addressing_direction dir, const addressing_option op) {
        switch (dir) {
        case addressing_direction::s:
            addr_s_ = op;
            break;
        case addressing_direction::t:
            addr_t_ = op;
            break;
        case addressing_direction::r:
            addr_r_ = op;
            break;
        }
        sampler_dirty_ = true;
    }

    void metal_texture::set_channel_swizzle(channel_swizzles swizz) {
        if (!mtl_texture_) {
            return;
        }

        id<MTLTexture> base_tex = (id<MTLTexture>)mtl_texture_;
        MTLTextureSwizzleChannels channels = MTLTextureSwizzleChannelsMake(
            channel_swizzle_to_mtl(swizz[0]),
            channel_swizzle_to_mtl(swizz[1]),
            channel_swizzle_to_mtl(swizz[2]),
            channel_swizzle_to_mtl(swizz[3]));

        if (mtl_swizzled_texture_) {
            [(id<MTLTexture>)mtl_swizzled_texture_ release];
            mtl_swizzled_texture_ = nullptr;
        }

        id<MTLTexture> view = [base_tex newTextureViewWithPixelFormat:base_tex.pixelFormat
                                                          textureType:base_tex.textureType
                                                               levels:NSMakeRange(0, base_tex.mipmapLevelCount)
                                                               slices:NSMakeRange(0, base_tex.arrayLength)
                                                              swizzle:channels];
        mtl_swizzled_texture_ = (void *)view;
    }

    void metal_texture::generate_mips() {
        // Phase 1 暂保留基础 mip 级别
    }

    void metal_texture::set_max_mip_level(const std::uint32_t max_mip) {
        max_mip_level_ = max_mip;
        sampler_dirty_ = true;
    }

    void *metal_texture::get_or_create_sampler(graphics_driver *driver) {
        if (!sampler_dirty_ && mtl_sampler_) {
            return mtl_sampler_;
        }

        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
        if (!device) {
            return nullptr;
        }

        release_sampler();

        MTLSamplerDescriptor *desc = [[MTLSamplerDescriptor alloc] init];
        desc.minFilter = filter_option_to_mtl_minmag(min_filter_);
        desc.magFilter = filter_option_to_mtl_minmag(mag_filter_);
        desc.mipFilter = filter_option_to_mtl_mip(min_filter_);
        desc.sAddressMode = addressing_option_to_mtl(addr_s_);
        desc.tAddressMode = addressing_option_to_mtl(addr_t_);
        desc.rAddressMode = addressing_option_to_mtl(addr_r_);
        desc.lodMaxClamp = static_cast<float>(std::max<std::uint32_t>(max_mip_level_, 1));

        id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:desc];
        [desc release];

        mtl_sampler_ = (void *)sampler;
        sampler_dirty_ = false;
        return mtl_sampler_;
    }

    metal_renderbuffer::~metal_renderbuffer() {
        if (mtl_texture_) {
            [(id<MTLTexture>)mtl_texture_ release];
            mtl_texture_ = nullptr;
        }
    }

    bool metal_renderbuffer::create(graphics_driver *driver, const vec2 &size, const texture_format format) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
        if (!device || size.x <= 0 || size.y <= 0) {
            return false;
        }

        if (mtl_texture_) {
            [(id<MTLTexture>)mtl_texture_ release];
            mtl_texture_ = nullptr;
        }

        size_ = size;
        format_ = format;

        MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
        desc.pixelFormat = texture_format_to_mtl_pixel_format(format, texture_data_type::ubyte);
        desc.width = static_cast<NSUInteger>(size.x);
        desc.height = static_cast<NSUInteger>(size.y);
        desc.textureType = MTLTextureType2D;
        desc.storageMode = MTLStorageModePrivate;
        desc.usage = MTLTextureUsageRenderTarget;

        id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
        [desc release];

        if (!tex) {
            return false;
        }

        mtl_texture_ = (void *)tex;
        return true;
    }

    void metal_renderbuffer::bind(graphics_driver * /*driver*/, const int /*binding*/) {
    }

    void metal_renderbuffer::unbind(graphics_driver * /*driver*/) {
    }
}
