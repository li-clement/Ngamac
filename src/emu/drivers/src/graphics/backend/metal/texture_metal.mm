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
#include <cstring>
#include <vector>

namespace eka2l1::drivers {
    static std::size_t bytes_per_pixel_for_mtl_format(MTLPixelFormat fmt) {
        switch (fmt) {
        case MTLPixelFormatR8Unorm:
        case MTLPixelFormatStencil8:
            return 1;
        case MTLPixelFormatRG8Unorm:
        case MTLPixelFormatDepth16Unorm:
#if TARGET_OS_IPHONE
        case MTLPixelFormatABGR4Unorm:
        case MTLPixelFormatBGR5A1Unorm:
        case MTLPixelFormatB5G6R5Unorm:
#endif
            return 2;
        case MTLPixelFormatDepth32Float:
            return 4;
        case MTLPixelFormatDepth32Float_Stencil8:
            return 8;
        default:
            return 4;
        }
    }

    static std::size_t source_bytes_per_pixel(const texture_format fmt, const texture_data_type dtype) {
        switch (dtype) {
        case texture_data_type::ushort:
        case texture_data_type::ushort_4_4_4_4:
        case texture_data_type::ushort_5_6_5:
        case texture_data_type::ushort_5_5_5_1:
            return 2;
        case texture_data_type::uint_24_8:
            return 4;
        default:
            break;
        }

        switch (fmt) {
        case texture_format::r:
        case texture_format::r8:
        case texture_format::stencil8:
            return 1;
        case texture_format::rg:
        case texture_format::rg8:
        case texture_format::rgba4:
        case texture_format::rgb5_a1:
        case texture_format::rgb565:
        case texture_format::depth16:
            return 2;
        case texture_format::rgb:
        case texture_format::bgr:
            return 3;
        case texture_format::rgba:
        case texture_format::bgra:
        case texture_format::depth_component:
        case texture_format::depth_stencil:
        case texture_format::depth24_stencil8:
            return 4;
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
        const std::size_t pixels_per_line, const texture_format data_format, const texture_data_type data_type,
        const void *data, const std::size_t data_size, const std::uint32_t unpack_alignment) {
        if (!mtl_texture_ || !data || size.x <= 0 || size.y <= 0) {
            return;
        }

        id<MTLTexture> tex = (id<MTLTexture>)mtl_texture_;
        const MTLPixelFormat dst_fmt = tex.pixelFormat;
        const std::size_t dst_bpp = bytes_per_pixel_for_mtl_format(dst_fmt);
        const std::size_t src_bpp = source_bytes_per_pixel(data_format, data_type);
        const std::size_t row_pixels = (pixels_per_line != 0) ? pixels_per_line : static_cast<std::size_t>(size.x);
        const std::size_t align = (unpack_alignment > 0) ? static_cast<std::size_t>(unpack_alignment) : 1;
        const std::size_t src_bytes_per_row = ((row_pixels * src_bpp) + align - 1) & ~(align - 1);

        const int w = size.x;
        const int h = size.y;

        // Bounds check when caller supplied data_size
        if (data_size > 0) {
            const std::size_t required = (static_cast<std::size_t>(h - 1) * src_bytes_per_row)
                + static_cast<std::size_t>(w) * src_bpp;
            if (required > data_size) {
                return;
            }
        }

        const bool direct_copy =
            (dst_fmt == MTLPixelFormatRGBA8Unorm && data_format == texture_format::rgba && data_type == texture_data_type::ubyte) ||
            (dst_fmt == MTLPixelFormatBGRA8Unorm && data_format == texture_format::bgra && data_type == texture_data_type::ubyte) ||
            (dst_fmt == MTLPixelFormatR8Unorm && (data_format == texture_format::r || data_format == texture_format::r8) && data_type == texture_data_type::ubyte) ||
            (dst_fmt == MTLPixelFormatRG8Unorm && (data_format == texture_format::rg || data_format == texture_format::rg8) && data_type == texture_data_type::ubyte);

        MTLRegion region = MTLRegionMake2D(
            static_cast<NSUInteger>(offset.x),
            static_cast<NSUInteger>(offset.y),
            static_cast<NSUInteger>(w),
            static_cast<NSUInteger>(h));

        if (direct_copy) {
            [tex replaceRegion:region
                   mipmapLevel:static_cast<NSUInteger>(mip_lvl)
                     withBytes:data
                   bytesPerRow:static_cast<NSUInteger>(src_bytes_per_row)];
            return;
        }

        // Convert / unpack source pixels to match destination MTLPixelFormat (RGBA8Unorm / BGRA8Unorm)
        if (dst_fmt == MTLPixelFormatRGBA8Unorm || dst_fmt == MTLPixelFormatBGRA8Unorm) {
            const bool dst_is_bgra = (dst_fmt == MTLPixelFormatBGRA8Unorm);
            const std::uint8_t *src = static_cast<const std::uint8_t *>(data);
            std::vector<std::uint8_t> converted(static_cast<std::size_t>(w) * static_cast<std::size_t>(h) * 4);

            for (int y = 0; y < h; ++y) {
                const std::uint8_t *row_src = src + static_cast<std::size_t>(y) * src_bytes_per_row;
                std::uint8_t *row_dst = converted.data() + static_cast<std::size_t>(y) * static_cast<std::size_t>(w) * 4;

                for (int x = 0; x < w; ++x) {
                    std::uint8_t r = 0, g = 0, b = 0, a = 255;

                    if (data_type == texture_data_type::ushort_5_6_5) {
                        const std::uint16_t p = static_cast<std::uint16_t>(row_src[x * 2] | (row_src[x * 2 + 1] << 8));
                        const std::uint8_t r5 = (p >> 11) & 0x1F;
                        const std::uint8_t g6 = (p >> 5) & 0x3F;
                        const std::uint8_t b5 = p & 0x1F;
                        r = static_cast<std::uint8_t>((r5 << 3) | (r5 >> 2));
                        g = static_cast<std::uint8_t>((g6 << 2) | (g6 >> 4));
                        b = static_cast<std::uint8_t>((b5 << 3) | (b5 >> 2));
                        a = 255;
                    } else if (data_type == texture_data_type::ushort_4_4_4_4) {
                        // GL_UNSIGNED_SHORT_4_4_4_4: bits 15..12 = R, 11..8 = G, 7..4 = B, 3..0 = A
                        const std::uint16_t p = static_cast<std::uint16_t>(row_src[x * 2] | (row_src[x * 2 + 1] << 8));
                        const std::uint8_t r4 = (p >> 12) & 0xF;
                        const std::uint8_t g4 = (p >> 8) & 0xF;
                        const std::uint8_t b4 = (p >> 4) & 0xF;
                        const std::uint8_t a4 = p & 0xF;
                        r = static_cast<std::uint8_t>((r4 << 4) | r4);
                        g = static_cast<std::uint8_t>((g4 << 4) | g4);
                        b = static_cast<std::uint8_t>((b4 << 4) | b4);
                        a = static_cast<std::uint8_t>((a4 << 4) | a4);
                    } else if (data_type == texture_data_type::ushort_5_5_5_1) {
                        const std::uint16_t p = static_cast<std::uint16_t>(row_src[x * 2] | (row_src[x * 2 + 1] << 8));
                        const std::uint8_t r5 = (p >> 11) & 0x1F;
                        const std::uint8_t g5 = (p >> 6) & 0x1F;
                        const std::uint8_t b5 = (p >> 1) & 0x1F;
                        r = static_cast<std::uint8_t>((r5 << 3) | (r5 >> 2));
                        g = static_cast<std::uint8_t>((g5 << 3) | (g5 >> 2));
                        b = static_cast<std::uint8_t>((b5 << 3) | (b5 >> 2));
                        a = (p & 1) ? 255 : 0;
                    } else if (data_format == texture_format::r || data_format == texture_format::r8) {
                        r = g = b = a = row_src[x];
                    } else if (data_format == texture_format::rg || data_format == texture_format::rg8) {
                        r = row_src[x * 2];
                        g = row_src[x * 2 + 1];
                        b = 0;
                        a = 255;
                    } else if (data_format == texture_format::rgb) {
                        r = row_src[x * 3];
                        g = row_src[x * 3 + 1];
                        b = row_src[x * 3 + 2];
                        a = 255;
                    } else if (data_format == texture_format::bgr) {
                        b = row_src[x * 3];
                        g = row_src[x * 3 + 1];
                        r = row_src[x * 3 + 2];
                        a = 255;
                    } else if (data_format == texture_format::bgra) {
                        b = row_src[x * 4];
                        g = row_src[x * 4 + 1];
                        r = row_src[x * 4 + 2];
                        a = row_src[x * 4 + 3];
                    } else {
                        r = row_src[x * 4];
                        g = row_src[x * 4 + 1];
                        b = row_src[x * 4 + 2];
                        a = row_src[x * 4 + 3];
                    }

                    if (dst_is_bgra) {
                        row_dst[x * 4 + 0] = b;
                        row_dst[x * 4 + 1] = g;
                        row_dst[x * 4 + 2] = r;
                        row_dst[x * 4 + 3] = a;
                    } else {
                        row_dst[x * 4 + 0] = r;
                        row_dst[x * 4 + 1] = g;
                        row_dst[x * 4 + 2] = b;
                        row_dst[x * 4 + 3] = a;
                    }
                }
            }

            [tex replaceRegion:region
                   mipmapLevel:static_cast<NSUInteger>(mip_lvl)
                     withBytes:converted.data()
                   bytesPerRow:static_cast<NSUInteger>(static_cast<std::size_t>(w) * 4)];
            return;
        }

        // Fallback for other formats
        const std::size_t fallback_bpr = ((row_pixels * dst_bpp) + align - 1) & ~(align - 1);
        [tex replaceRegion:region
               mipmapLevel:static_cast<NSUInteger>(mip_lvl)
                 withBytes:data
               bytesPerRow:static_cast<NSUInteger>(fallback_bpr)];
    }

    void metal_texture::bind(graphics_driver *driver, const int binding) {
        if (!driver) {
            return;
        }
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        mtl_drv->set_bound_texture(binding, this);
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
        desc.maxAnisotropy = static_cast<NSUInteger>(std::clamp<int>(static_cast<int>(max_anisotropy_), 1, 16));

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
