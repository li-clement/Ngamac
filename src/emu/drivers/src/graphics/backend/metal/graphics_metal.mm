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

#include <common/algorithm.h>
#include <common/log.h>
#include <common/platform.h>

#include <drivers/graphics/backend/metal/common_metal.h>
#include <drivers/graphics/backend/metal/graphics_metal.h>
#include <drivers/graphics/backend/metal/texture_metal.h>

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif

#include <algorithm>
#include <cmath>
#include <cstring>
#include <vector>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/type_ptr.hpp>

namespace eka2l1::drivers {
    static constexpr NSUInteger METAL_MAX_IN_FLIGHT_FRAMES = 3;

    // 2D 精灵、画刷、遮罩与线条内置 Metal 着色器源码
    static const char *METAL_2D_SHADER_SOURCE = R"(
#include <metal_stdlib>
using namespace metal;

struct SpriteUniforms {
    float4x4 proj;
    float4x4 model;
    float4 color;
    float invert_mask;
    float flat_blend;
    float2 _pad;
};

struct SpriteIn {
    float2 position [[attribute(0)]];
    float2 texcoord [[attribute(1)]];
};

struct SpriteOut {
    float4 position [[position]];
    float2 texcoord;
};

struct BrushIn {
    float2 position [[attribute(0)]];
};

struct BrushOut {
    float4 position [[position]];
};

vertex SpriteOut sprite_vertex(SpriteIn in [[stage_in]], constant SpriteUniforms &u [[buffer(1)]]) {
    SpriteOut out;
    out.position = u.proj * u.model * float4(in.position, 0.0, 1.0);
    out.texcoord = in.texcoord;
    return out;
}

fragment float4 sprite_fragment(SpriteOut in [[stage_in]],
                                texture2d<float> tex [[texture(0)]],
                                sampler samp [[sampler(0)]],
                                constant SpriteUniforms &u [[buffer(1)]]) {
    float4 sampled = tex.sample(samp, in.texcoord);
    return sampled * (u.color / 255.0);
}

fragment float4 mask_fragment(SpriteOut in [[stage_in]],
                              texture2d<float> src_tex [[texture(0)]],
                              texture2d<float> mask_tex [[texture(1)]],
                              sampler samp [[sampler(0)]],
                              constant SpriteUniforms &u [[buffer(1)]]) {
    float4 src_col = src_tex.sample(samp, in.texcoord);
    float4 mask_col = mask_tex.sample(samp, in.texcoord);
    float alpha = (u.invert_mask > 0.5) ? (1.0 - mask_col.r) : mask_col.r;
    if (u.flat_blend > 0.5) {
        return float4(src_col.rgb * (u.color.rgb / 255.0), src_col.a * alpha * (u.color.a / 255.0));
    }
    return float4(src_col.rgb * (u.color.rgb / 255.0), alpha * (u.color.a / 255.0));
}

vertex BrushOut brush_vertex(BrushIn in [[stage_in]], constant SpriteUniforms &u [[buffer(1)]]) {
    BrushOut out;
    out.position = u.proj * u.model * float4(in.position, 0.0, 1.0);
    return out;
}

fragment float4 brush_fragment(constant SpriteUniforms &u [[buffer(1)]]) {
    return u.color / 255.0;
}
)";

    struct metal_sprite_uniforms {
        float proj[16];
        float model[16];
        float color[4];
        float invert_mask;
        float flat_blend;
        float pad[2];
    };

    struct metal_sprite_vertex {
        float pos[2];
        float uv[2];
    };

    static MTLColorWriteMask to_mtl_color_write_mask(std::uint8_t mask) {
        MTLColorWriteMask out = MTLColorWriteMaskNone;
        if (mask & 1) out |= MTLColorWriteMaskRed;
        if (mask & 2) out |= MTLColorWriteMaskGreen;
        if (mask & 4) out |= MTLColorWriteMaskBlue;
        if (mask & 8) out |= MTLColorWriteMaskAlpha;
        return out;
    }

    static bool mtl_format_has_stencil(MTLPixelFormat fmt) {
        return fmt == MTLPixelFormatStencil8 || fmt == MTLPixelFormatDepth32Float_Stencil8
#if !TARGET_OS_IPHONE
            || fmt == MTLPixelFormatDepth24Unorm_Stencil8
#endif
            ;
    }

    static std::uint64_t fnv1a_mix(std::uint64_t h, std::uint64_t v) {
        h ^= v;
        return h * 1099511628211ULL;
    }

    metal_graphics_driver::metal_graphics_driver(const window_system_info &info)
        : shared_graphics_driver(graphic_api::metal) {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            LOG_CRITICAL(DRIVER_GRAPHICS, "Failed to create MTLDevice!");
            return;
        }

        mtl_device_ = (void *)device;
        mtl_command_queue_ = (void *)[device newCommandQueue];
        frame_semaphore_ = (void *)dispatch_semaphore_create(METAL_MAX_IN_FLIGHT_FRAMES);
        list_queue_.max_pending_count_ = 128;

#if TARGET_OS_IPHONE
        max_texture_size_ = 4096;
#else
        max_texture_size_ = [device supportsFamily:MTLGPUFamilyApple1] ? 16384 : 8192;
#endif

        LOG_INFO(DRIVER_GRAPHICS, "Metal graphics driver initialized on GPU: {}", [[device name] UTF8String]);

        if (info.render_surface) {
            attach_layer_to_surface(info.render_surface);
        }

        if (info.surface_width > 0 && info.surface_height > 0) {
            new_surface_size_ = eka2l1::vec2(static_cast<int>(info.surface_width), static_cast<int>(info.surface_height));
            current_fb_width = static_cast<int>(info.surface_width);
            current_fb_height = static_cast<int>(info.surface_height);
            swapchain_size = new_surface_size_;
            shared_graphics_driver::set_viewport(eka2l1::rect(eka2l1::vec2(0, 0), swapchain_size));
        }

        do_init();
    }

    metal_graphics_driver::~metal_graphics_driver() {
        end_render_encoder();
        if (current_drawable_) {
            [(id<CAMetalDrawable>)current_drawable_ release];
            current_drawable_ = nullptr;
        }
        // 若存在已创建但未提交的 command buffer，需提交并等待完成，确保 completedHandler 归还信号量
        if (current_command_buffer_) {
            id<MTLCommandBuffer> cmd_buf = (id<MTLCommandBuffer>)current_command_buffer_;
            [cmd_buf commit];
            [cmd_buf waitUntilCompleted];
            [cmd_buf release];
            current_command_buffer_ = nullptr;
        }

        // 等待所有在飞帧完成并将信号量计数恢复到初始值，避免 libdispatch 销毁信号量时崩溃
        if (frame_semaphore_) {
            dispatch_semaphore_t sem = (dispatch_semaphore_t)frame_semaphore_;
            for (NSUInteger i = 0; i < METAL_MAX_IN_FLIGHT_FRAMES; ++i) {
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
            }
            for (NSUInteger i = 0; i < METAL_MAX_IN_FLIGHT_FRAMES; ++i) {
                dispatch_semaphore_signal(sem);
            }
        }

        bmp_textures.clear();
        graphic_objects.clear();

        for (auto &kv : pso_cache_) {
            if (kv.second) [(id<MTLRenderPipelineState>)kv.second release];
        }
        pso_cache_.clear();

        for (auto &kv : pso_3d_cache_) {
            if (kv.second) [(id<MTLRenderPipelineState>)kv.second release];
        }
        pso_3d_cache_.clear();

        for (auto &kv : dss_cache_) {
            if (kv.second) [(id<MTLDepthStencilState>)kv.second release];
        }
        dss_cache_.clear();

        auto release_obj = [](void *&ptr) {
            if (ptr) {
                [(id)ptr release];
                ptr = nullptr;
            }
        };

        release_obj(builtin_library_);
        release_obj(default_sampler_);
        release_obj(dummy_white_texture_);
        release_obj(sprite_ibo_);
        release_obj(brush_vbo_);
        release_obj(mtl_layer_);
        release_obj(mtl_command_queue_);
        release_obj(mtl_device_);

        if (frame_semaphore_) {
            dispatch_release((dispatch_semaphore_t)frame_semaphore_);
            frame_semaphore_ = nullptr;
        }
    }

    void metal_graphics_driver::attach_layer_to_surface(void *surface) {
        if (!surface || !mtl_device_) {
            return;
        }

        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;

        auto configure_layer = ^(CAMetalLayer *layer) {
            layer.device = device;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            layer.framebufferOnly = YES;
            layer.maximumDrawableCount = METAL_MAX_IN_FLIGHT_FRAMES;

            if (mtl_layer_) {
                [(CAMetalLayer *)mtl_layer_ release];
            }
            mtl_layer_ = (void *)[layer retain];
        };

        // CAMetalLayer 属性设置（如 SDL_Metal_GetLayer 返回的图层）可直接在本线程执行，
        // 避免主线程正阻塞等待图形线程初始化完成时发生 dispatch_sync(main_queue) 死锁。
        id obj = (id)surface;
        if ([obj isKindOfClass:[CAMetalLayer class]]) {
            configure_layer((CAMetalLayer *)obj);
            return;
        }

        dispatch_block_t block = ^{
#if TARGET_OS_IPHONE
            UIView *view = (UIView *)surface;
            if ([view.layer isKindOfClass:[CAMetalLayer class]]) {
                configure_layer((CAMetalLayer *)view.layer);
            } else {
                CAMetalLayer *layer = [CAMetalLayer layer];
                layer.frame = view.bounds;
                layer.contentsScale = view.contentScaleFactor;
                [view.layer addSublayer:layer];
                configure_layer(layer);
            }
#else
            NSView *view = (NSView *)surface;
            [view setWantsLayer:YES];
            if ([view.layer isKindOfClass:[CAMetalLayer class]]) {
                configure_layer((CAMetalLayer *)view.layer);
            } else {
                CAMetalLayer *layer = [CAMetalLayer layer];
                layer.frame = view.bounds;
                if (view.window) {
                    layer.contentsScale = view.window.backingScaleFactor;
                }
                [view setLayer:layer];
                configure_layer(layer);
            }
#endif
        };

        if ([NSThread isMainThread]) {
            block();
        } else {
            dispatch_sync(dispatch_get_main_queue(), block);
        }
    }

    void metal_graphics_driver::do_init() {
        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
        if (!device) {
            return;
        }

        NSString *src = [[NSString alloc] initWithUTF8String:METAL_2D_SHADER_SOURCE];
        NSError *err = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:src options:nil error:&err];
        [src release];

        if (!lib) {
            LOG_CRITICAL(DRIVER_GRAPHICS, "Failed to compile built-in Metal 2D shaders: {}",
                err ? [[err localizedDescription] UTF8String] : "unknown error");
            return;
        }

        builtin_library_ = (void *)lib;

        static const std::uint16_t indices[] = { 0, 1, 2, 0, 3, 1 };
        sprite_ibo_ = (void *)[device newBufferWithBytes:indices length:sizeof(indices) options:MTLResourceStorageModeShared];

        static const float brush_verts[] = {
            0.0f, 1.0f,
            1.0f, 0.0f,
            0.0f, 0.0f,
            1.0f, 1.0f
        };
        brush_vbo_ = (void *)[device newBufferWithBytes:brush_verts length:sizeof(brush_verts) options:MTLResourceStorageModeShared];

        MTLSamplerDescriptor *sdesc = [[MTLSamplerDescriptor alloc] init];
        sdesc.minFilter = MTLSamplerMinMagFilterLinear;
        sdesc.magFilter = MTLSamplerMinMagFilterLinear;
        sdesc.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sdesc.tAddressMode = MTLSamplerAddressModeClampToEdge;
        default_sampler_ = (void *)[device newSamplerStateWithDescriptor:sdesc];
        [sdesc release];

        // 1x1 白色占位纹理，避免未绑定纹理槽位时触发 Metal 验证错误
        MTLTextureDescriptor *wdesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         width:1
                                                                                        height:1
                                                                                     mipmapped:NO];
        wdesc.storageMode = [device hasUnifiedMemory] ? MTLStorageModeShared : MTLStorageModeManaged;
        wdesc.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> wtex = [device newTextureWithDescriptor:wdesc];
        if (wtex) {
            const std::uint32_t white = 0xFFFFFFFFu;
            [wtex replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&white bytesPerRow:4];
            dummy_white_texture_ = (void *)wtex;
        }
    }

    std::uint32_t metal_graphics_driver::active_color_pixel_format() const {
        if (active_framebuffer_) {
            const auto &colors = active_framebuffer_->get_color_buffers();
            if (!colors.empty() && colors[0]) {
                id<MTLTexture> tex = (id<MTLTexture>)reinterpret_cast<void *>(colors[0]->driver_handle());
                if (tex) {
                    return static_cast<std::uint32_t>(tex.pixelFormat);
                }
            }
            return static_cast<std::uint32_t>(MTLPixelFormatRGBA8Unorm);
        }
        return static_cast<std::uint32_t>(MTLPixelFormatBGRA8Unorm);
    }

    std::uint32_t metal_graphics_driver::active_depth_pixel_format() const {
        if (active_framebuffer_ && active_framebuffer_->get_depth_buffer()) {
            id<MTLTexture> dtex = (id<MTLTexture>)reinterpret_cast<void *>(active_framebuffer_->get_depth_buffer()->driver_handle());
            if (dtex) {
                return static_cast<std::uint32_t>(dtex.pixelFormat);
            }
        }
        return static_cast<std::uint32_t>(MTLPixelFormatInvalid);
    }

    std::uint32_t metal_graphics_driver::active_stencil_pixel_format() const {
        if (active_framebuffer_ && active_framebuffer_->get_stencil_buffer()) {
            id<MTLTexture> stex = (id<MTLTexture>)reinterpret_cast<void *>(active_framebuffer_->get_stencil_buffer()->driver_handle());
            if (stex && mtl_format_has_stencil(stex.pixelFormat)) {
                return static_cast<std::uint32_t>(stex.pixelFormat);
            }
        }
        return static_cast<std::uint32_t>(MTLPixelFormatInvalid);
    }

    void *metal_graphics_driver::get_or_create_2d_pso(builtin_shader_kind kind, std::uint32_t color_pixel_format,
        std::uint32_t depth_pixel_format, std::uint32_t stencil_pixel_format) {
        if (!mtl_device_ || !builtin_library_) {
            return nullptr;
        }

        std::uint64_t key = 14695981039346656037ULL;
        key = fnv1a_mix(key, static_cast<std::uint64_t>(kind));
        key = fnv1a_mix(key, color_pixel_format);
        key = fnv1a_mix(key, depth_pixel_format);
        key = fnv1a_mix(key, stencil_pixel_format);
        key = fnv1a_mix(key, state_.blend_enabled ? 1ULL : 0ULL);
        key = fnv1a_mix(key, state_.color_mask);
        if (state_.blend_enabled) {
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_eq_rgb));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_eq_alpha));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_src_rgb));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_dst_rgb));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_src_alpha));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_dst_alpha));
        }

        auto it = pso_cache_.find(key);
        if (it != pso_cache_.end()) {
            return it->second;
        }

        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
        id<MTLLibrary> lib = (id<MTLLibrary>)builtin_library_;

        NSString *vert_name = @"sprite_vertex";
        NSString *frag_name = @"sprite_fragment";
        bool has_texcoord = true;

        switch (kind) {
        case builtin_shader_kind::sprite:
            vert_name = @"sprite_vertex";
            frag_name = @"sprite_fragment";
            has_texcoord = true;
            break;
        case builtin_shader_kind::mask:
            vert_name = @"sprite_vertex";
            frag_name = @"mask_fragment";
            has_texcoord = true;
            break;
        case builtin_shader_kind::brush:
        case builtin_shader_kind::pen:
            vert_name = @"brush_vertex";
            frag_name = @"brush_fragment";
            has_texcoord = false;
            break;
        }

        id<MTLFunction> vf = [lib newFunctionWithName:vert_name];
        id<MTLFunction> ff = [lib newFunctionWithName:frag_name];
        if (!vf || !ff) {
            [vf release];
            [ff release];
            return nullptr;
        }

        MTLVertexDescriptor *vdesc = [[MTLVertexDescriptor alloc] init];
        vdesc.attributes[0].format = MTLVertexFormatFloat2;
        vdesc.attributes[0].offset = 0;
        vdesc.attributes[0].bufferIndex = 0;

        if (has_texcoord) {
            vdesc.attributes[1].format = MTLVertexFormatFloat2;
            vdesc.attributes[1].offset = sizeof(float) * 2;
            vdesc.attributes[1].bufferIndex = 0;
            vdesc.layouts[0].stride = sizeof(float) * 4;
        } else {
            vdesc.layouts[0].stride = sizeof(float) * 2;
        }

        MTLRenderPipelineDescriptor *pdesc = [[MTLRenderPipelineDescriptor alloc] init];
        pdesc.vertexFunction = vf;
        pdesc.fragmentFunction = ff;
        pdesc.vertexDescriptor = vdesc;
        pdesc.colorAttachments[0].pixelFormat = static_cast<MTLPixelFormat>(color_pixel_format);
        pdesc.colorAttachments[0].writeMask = to_mtl_color_write_mask(state_.color_mask);
        pdesc.depthAttachmentPixelFormat = static_cast<MTLPixelFormat>(depth_pixel_format);
        pdesc.stencilAttachmentPixelFormat = static_cast<MTLPixelFormat>(stencil_pixel_format);

        if (state_.blend_enabled) {
            pdesc.colorAttachments[0].blendingEnabled = YES;
            pdesc.colorAttachments[0].rgbBlendOperation = blend_equation_to_mtl(state_.blend_eq_rgb);
            pdesc.colorAttachments[0].alphaBlendOperation = blend_equation_to_mtl(state_.blend_eq_alpha);
            pdesc.colorAttachments[0].sourceRGBBlendFactor = blend_factor_to_mtl(state_.blend_src_rgb);
            pdesc.colorAttachments[0].destinationRGBBlendFactor = blend_factor_to_mtl(state_.blend_dst_rgb);
            pdesc.colorAttachments[0].sourceAlphaBlendFactor = blend_factor_to_mtl(state_.blend_src_alpha);
            pdesc.colorAttachments[0].destinationAlphaBlendFactor = blend_factor_to_mtl(state_.blend_dst_alpha);
        } else {
            pdesc.colorAttachments[0].blendingEnabled = NO;
        }

        NSError *err = nil;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:pdesc error:&err];
        if (!pso && err) {
            LOG_ERROR(DRIVER_GRAPHICS, "Failed to build Metal 2D PSO ({}/{}): {}",
                [vert_name UTF8String], [frag_name UTF8String], [[err localizedDescription] UTF8String]);
        }

        [pdesc release];
        [vdesc release];
        [vf release];
        [ff release];

        if (pso) {
            pso_cache_.emplace(key, (void *)pso);
        }
        return (void *)pso;
    }

    void *metal_graphics_driver::get_or_create_3d_pso() {
        if (!mtl_device_ || !active_program_ || !active_program_->vertex_function() || !active_program_->fragment_function()) {
            return nullptr;
        }

        const std::uint32_t color_fmt = active_color_pixel_format();
        const std::uint32_t depth_fmt = active_depth_pixel_format();
        const std::uint32_t stencil_fmt = active_stencil_pixel_format();
        const std::uint64_t vdesc_hash = active_input_descriptors_ ? active_input_descriptors_->layout_hash() : 0ULL;

        std::uint64_t key = 14695981039346656037ULL;
        key = fnv1a_mix(key, active_program_->program_id());
        key = fnv1a_mix(key, vdesc_hash);
        key = fnv1a_mix(key, color_fmt);
        key = fnv1a_mix(key, depth_fmt);
        key = fnv1a_mix(key, stencil_fmt);
        key = fnv1a_mix(key, state_.blend_enabled ? 1ULL : 0ULL);
        key = fnv1a_mix(key, state_.color_mask);
        if (state_.blend_enabled) {
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_eq_rgb));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_eq_alpha));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_src_rgb));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_dst_rgb));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_src_alpha));
            key = fnv1a_mix(key, static_cast<std::uint64_t>(state_.blend_dst_alpha));
        }

        auto it = pso_3d_cache_.find(key);
        if (it != pso_3d_cache_.end()) {
            return it->second;
        }

        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
        MTLRenderPipelineDescriptor *pdesc = [[MTLRenderPipelineDescriptor alloc] init];
        pdesc.vertexFunction = (id<MTLFunction>)active_program_->vertex_function();
        pdesc.fragmentFunction = (id<MTLFunction>)active_program_->fragment_function();
        if (active_input_descriptors_ && active_input_descriptors_->native_descriptor()) {
            pdesc.vertexDescriptor = (MTLVertexDescriptor *)active_input_descriptors_->native_descriptor();
        }

        pdesc.colorAttachments[0].pixelFormat = static_cast<MTLPixelFormat>(color_fmt);
        pdesc.colorAttachments[0].writeMask = to_mtl_color_write_mask(state_.color_mask);
        pdesc.depthAttachmentPixelFormat = static_cast<MTLPixelFormat>(depth_fmt);
        pdesc.stencilAttachmentPixelFormat = static_cast<MTLPixelFormat>(stencil_fmt);

        if (state_.blend_enabled) {
            pdesc.colorAttachments[0].blendingEnabled = YES;
            pdesc.colorAttachments[0].rgbBlendOperation = blend_equation_to_mtl(state_.blend_eq_rgb);
            pdesc.colorAttachments[0].alphaBlendOperation = blend_equation_to_mtl(state_.blend_eq_alpha);
            pdesc.colorAttachments[0].sourceRGBBlendFactor = blend_factor_to_mtl(state_.blend_src_rgb);
            pdesc.colorAttachments[0].destinationRGBBlendFactor = blend_factor_to_mtl(state_.blend_dst_rgb);
            pdesc.colorAttachments[0].sourceAlphaBlendFactor = blend_factor_to_mtl(state_.blend_src_alpha);
            pdesc.colorAttachments[0].destinationAlphaBlendFactor = blend_factor_to_mtl(state_.blend_dst_alpha);
        } else {
            pdesc.colorAttachments[0].blendingEnabled = NO;
        }

        NSError *err = nil;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:pdesc error:&err];
        if (!pso && err) {
            LOG_ERROR(DRIVER_GRAPHICS, "Failed to build Metal 3D PSO: {}", [[err localizedDescription] UTF8String]);
        }
        [pdesc release];

        if (pso) {
            pso_3d_cache_.emplace(key, (void *)pso);
        }
        return (void *)pso;
    }

    void *metal_graphics_driver::get_or_create_depth_stencil_state(bool has_depth, bool has_stencil) {
        if (!mtl_device_) {
            return nullptr;
        }

        const bool depth_on = has_depth && state_.depth_test_enabled;
        const bool depth_write = depth_on && state_.depth_write_enabled;
        const bool stencil_on = has_stencil && state_.stencil_test_enabled;

        std::uint64_t key = 14695981039346656037ULL;
        key = fnv1a_mix(key, depth_on ? 1ULL : 0ULL);
        key = fnv1a_mix(key, depth_write ? 1ULL : 0ULL);
        key = fnv1a_mix(key, depth_on ? static_cast<std::uint64_t>(state_.depth_func) : 0ULL);
        key = fnv1a_mix(key, stencil_on ? 1ULL : 0ULL);

        if (stencil_on) {
            auto mix_face = [&](const stencil_face_state &f) {
                key = fnv1a_mix(key, static_cast<std::uint64_t>(f.func));
                key = fnv1a_mix(key, f.read_mask);
                key = fnv1a_mix(key, f.write_mask);
                key = fnv1a_mix(key, static_cast<std::uint64_t>(f.sfail));
                key = fnv1a_mix(key, static_cast<std::uint64_t>(f.dpfail));
                key = fnv1a_mix(key, static_cast<std::uint64_t>(f.dppass));
            };
            mix_face(state_.stencil_front);
            mix_face(state_.stencil_back);
        }

        auto it = dss_cache_.find(key);
        if (it != dss_cache_.end()) {
            return it->second;
        }

        MTLDepthStencilDescriptor *dsd = [[MTLDepthStencilDescriptor alloc] init];
        dsd.depthCompareFunction = depth_on ? condition_func_to_mtl(state_.depth_func) : MTLCompareFunctionAlways;
        dsd.depthWriteEnabled = depth_write ? YES : NO;

        if (stencil_on) {
            auto make_stencil_desc = [](const stencil_face_state &f) {
                MTLStencilDescriptor *sd = [[MTLStencilDescriptor alloc] init];
                sd.stencilCompareFunction = condition_func_to_mtl(f.func);
                sd.stencilFailureOperation = stencil_action_to_mtl(f.sfail);
                sd.depthFailureOperation = stencil_action_to_mtl(f.dpfail);
                sd.depthStencilPassOperation = stencil_action_to_mtl(f.dppass);
                sd.readMask = f.read_mask;
                sd.writeMask = f.write_mask;
                return sd;
            };
            MTLStencilDescriptor *front = make_stencil_desc(state_.stencil_front);
            MTLStencilDescriptor *back = make_stencil_desc(state_.stencil_back);
            dsd.frontFaceStencil = front;
            dsd.backFaceStencil = back;
            [front release];
            [back release];
        }

        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
        id<MTLDepthStencilState> dss = [device newDepthStencilStateWithDescriptor:dsd];
        [dsd release];

        if (dss) {
            dss_cache_.emplace(key, (void *)dss);
        }
        return (void *)dss;
    }

    bool metal_graphics_driver::ensure_command_buffer() {
        if (current_command_buffer_) {
            return true;
        }

        if (!mtl_command_queue_) {
            return false;
        }

        if (frame_semaphore_) {
            dispatch_semaphore_wait((dispatch_semaphore_t)frame_semaphore_, DISPATCH_TIME_FOREVER);
        }

        id<MTLCommandQueue> queue = (id<MTLCommandQueue>)mtl_command_queue_;
        id<MTLCommandBuffer> cmd_buf = [[queue commandBuffer] retain];
        if (!cmd_buf) {
            if (frame_semaphore_) {
                dispatch_semaphore_signal((dispatch_semaphore_t)frame_semaphore_);
            }
            return false;
        }

        dispatch_semaphore_t sem = (dispatch_semaphore_t)frame_semaphore_;
        if (sem) {
            dispatch_retain(sem);
        }
        [cmd_buf addCompletedHandler:^(id<MTLCommandBuffer> /*cb*/) {
            if (sem) {
                dispatch_semaphore_signal(sem);
                dispatch_release(sem);
            }
        }];

        current_command_buffer_ = (void *)cmd_buf;
        return true;
    }

    void metal_graphics_driver::end_render_encoder() {
        if (current_render_encoder_) {
            [(id<MTLRenderCommandEncoder>)current_render_encoder_ endEncoding];
            [(id<MTLRenderCommandEncoder>)current_render_encoder_ release];
            current_render_encoder_ = nullptr;
        }
    }

    void metal_graphics_driver::flush_and_wait() {
        end_render_encoder();
        if (current_command_buffer_) {
            id<MTLCommandBuffer> cmd_buf = (id<MTLCommandBuffer>)current_command_buffer_;
            [cmd_buf commit];
            [cmd_buf waitUntilCompleted];
            [cmd_buf release];
            current_command_buffer_ = nullptr;
        }
    }

    bool metal_graphics_driver::ensure_render_encoder() {
        if (current_render_encoder_) {
            return true;
        }

        if (!ensure_command_buffer()) {
            return false;
        }

        MTLRenderPassDescriptor *rpd = [[MTLRenderPassDescriptor alloc] init];

        if (active_framebuffer_) {
            const auto &colors = active_framebuffer_->get_color_buffers();
            if (!colors.empty() && colors[0]) {
                id<MTLTexture> tex = (id<MTLTexture>)reinterpret_cast<void *>(colors[0]->driver_handle());
                if (!tex) {
                    [rpd release];
                    return false;
                }
                rpd.colorAttachments[0].texture = tex;
                rpd.colorAttachments[0].loadAction = pending_clear_color_ ? MTLLoadActionClear : MTLLoadActionLoad;
                rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                rpd.colorAttachments[0].clearColor = MTLClearColorMake(clear_color_[0], clear_color_[1], clear_color_[2], clear_color_[3]);
            } else {
                [rpd release];
                return false;
            }

            if (active_framebuffer_->get_depth_buffer()) {
                id<MTLTexture> dtex = (id<MTLTexture>)reinterpret_cast<void *>(active_framebuffer_->get_depth_buffer()->driver_handle());
                if (dtex) {
                    rpd.depthAttachment.texture = dtex;
                    rpd.depthAttachment.loadAction = pending_clear_depth_ ? MTLLoadActionClear : MTLLoadActionLoad;
                    rpd.depthAttachment.storeAction = MTLStoreActionStore;
                    rpd.depthAttachment.clearDepth = clear_depth_;
                }
            }

            if (active_framebuffer_->get_stencil_buffer()) {
                id<MTLTexture> stex = (id<MTLTexture>)reinterpret_cast<void *>(active_framebuffer_->get_stencil_buffer()->driver_handle());
                if (stex && mtl_format_has_stencil(stex.pixelFormat)) {
                    rpd.stencilAttachment.texture = stex;
                    rpd.stencilAttachment.loadAction = pending_clear_stencil_ ? MTLLoadActionClear : MTLLoadActionLoad;
                    rpd.stencilAttachment.storeAction = MTLStoreActionStore;
                    rpd.stencilAttachment.clearStencil = clear_stencil_;
                }
            }
        } else {
            if (!mtl_layer_) {
                [rpd release];
                return false;
            }

            if (!current_drawable_) {
                CAMetalLayer *layer = (CAMetalLayer *)mtl_layer_;
                id<CAMetalDrawable> drawable = [[layer nextDrawable] retain];
                if (!drawable) {
                    [rpd release];
                    return false;
                }
                current_drawable_ = (void *)drawable;
            }

            id<CAMetalDrawable> drawable = (id<CAMetalDrawable>)current_drawable_;
            rpd.colorAttachments[0].texture = drawable.texture;
            rpd.colorAttachments[0].loadAction = pending_clear_color_ ? MTLLoadActionClear : MTLLoadActionLoad;
            rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(clear_color_[0], clear_color_[1], clear_color_[2], clear_color_[3]);
        }

        pending_clear_color_ = false;
        pending_clear_depth_ = false;
        pending_clear_stencil_ = false;

        id<MTLCommandBuffer> cmd_buf = (id<MTLCommandBuffer>)current_command_buffer_;
        id<MTLRenderCommandEncoder> enc = [[cmd_buf renderCommandEncoderWithDescriptor:rpd] retain];
        [rpd release];

        if (!enc) {
            return false;
        }

        current_render_encoder_ = (void *)enc;
        apply_viewport_and_scissor();
        return true;
    }

    void metal_graphics_driver::apply_viewport_and_scissor() {
        if (!current_render_encoder_) {
            return;
        }

        int target_w = std::max(current_fb_width, 1);
        int target_h = std::max(current_fb_height, 1);

        if (active_framebuffer_) {
            const auto &colors = active_framebuffer_->get_color_buffers();
            if (!colors.empty() && colors[0]) {
                id<MTLTexture> tex = (id<MTLTexture>)reinterpret_cast<void *>(colors[0]->driver_handle());
                if (tex) {
                    target_w = static_cast<int>(tex.width);
                    target_h = static_cast<int>(tex.height);
                }
            }
        } else if (current_drawable_) {
            id<MTLTexture> tex = ((id<CAMetalDrawable>)current_drawable_).texture;
            if (tex) {
                target_w = static_cast<int>(tex.width);
                target_h = static_cast<int>(tex.height);
            }
        }

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;

        const int vp_h = std::abs(state_.viewport_rect.size.y);
        if (state_.viewport_valid && state_.viewport_rect.size.x > 0 && vp_h > 0) {
            MTLViewport vp;
            vp.originX = static_cast<double>(state_.viewport_rect.top.x);
            vp.originY = static_cast<double>(state_.viewport_rect.top.y);
            vp.width = static_cast<double>(state_.viewport_rect.size.x);
            vp.height = static_cast<double>(vp_h);
            vp.znear = static_cast<double>(state_.depth_range_min);
            vp.zfar = static_cast<double>(state_.depth_range_max);
            [enc setViewport:vp];
        } else {
            MTLViewport vp = {
                0.0, 0.0,
                static_cast<double>(target_w), static_cast<double>(target_h),
                static_cast<double>(state_.depth_range_min), static_cast<double>(state_.depth_range_max)
            };
            [enc setViewport:vp];
        }

        const int sc_h = std::abs(state_.scissor_rect.size.y);
        if (state_.scissor_enabled && state_.scissor_rect.size.x > 0 && sc_h > 0) {
            const int sx = std::clamp<int>(state_.scissor_rect.top.x, 0, std::max(target_w - 1, 0));
            const int sy = std::clamp<int>(state_.scissor_rect.top.y, 0, std::max(target_h - 1, 0));
            const int sw = std::clamp<int>(state_.scissor_rect.size.x, 0, std::max(target_w - sx, 0));
            const int sh = std::clamp<int>(sc_h, 0, std::max(target_h - sy, 0));
            if (sw > 0 && sh > 0) {
                [enc setScissorRect:MTLScissorRect{
                    static_cast<NSUInteger>(sx),
                    static_cast<NSUInteger>(sy),
                    static_cast<NSUInteger>(sw),
                    static_cast<NSUInteger>(sh)
                }];
            } else {
                [enc setScissorRect:MTLScissorRect{ 0, 0, 1, 1 }];
            }
        } else {
            [enc setScissorRect:MTLScissorRect{
                0, 0,
                static_cast<NSUInteger>(std::max(target_w, 1)),
                static_cast<NSUInteger>(std::max(target_h, 1))
            }];
        }
    }

    void metal_graphics_driver::set_active_framebuffer(metal_framebuffer *fb) {
        if (active_framebuffer_ != fb) {
            end_render_encoder();
            active_framebuffer_ = fb;
        }
    }

    void metal_graphics_driver::set_bound_texture(const int slot, metal_texture *tex) {
        if (slot >= 0 && static_cast<std::size_t>(slot) < MAX_TEXTURE_SLOTS) {
            bound_textures_[static_cast<std::size_t>(slot)] = tex;
        }
    }

    void metal_graphics_driver::bind_swapchain_framebuf() {
        if (surface_update_needed_) {
            attach_layer_to_surface(new_surface_);
            surface_update_needed_ = false;
        }

        if (new_surface_size_.x > 0 && new_surface_size_.y > 0 && mtl_layer_) {
            CAMetalLayer *layer = (CAMetalLayer *)mtl_layer_;
            layer.drawableSize = CGSizeMake(static_cast<CGFloat>(new_surface_size_.x), static_cast<CGFloat>(new_surface_size_.y));
            new_surface_size_ = { -1, -1 };
        }

        set_active_framebuffer(nullptr);
    }

    void metal_graphics_driver::clear(command &cmd) {
        float clear_val[6] = { 0.0f };
        const std::uint8_t clear_bits = static_cast<std::uint8_t>(cmd.data_[3]);

        unpack_to_two_floats(cmd.data_[0], clear_val[0], clear_val[1]);
        unpack_to_two_floats(cmd.data_[1], clear_val[2], clear_val[3]);
        unpack_to_two_floats(cmd.data_[2], clear_val[4], clear_val[5]);

        bool need_pass_clear = false;

        if (clear_bits & draw_buffer_bit_color_buffer) {
            clear_color_[0] = clear_val[0];
            clear_color_[1] = clear_val[1];
            clear_color_[2] = clear_val[2];
            clear_color_[3] = clear_val[3];
            pending_clear_color_ = true;
            need_pass_clear = true;
        }
        if (clear_bits & draw_buffer_bit_depth_buffer) {
            clear_depth_ = clear_val[4];
            pending_clear_depth_ = true;
            need_pass_clear = true;
        }
        if (clear_bits & draw_buffer_bit_stencil_buffer) {
            clear_stencil_ = static_cast<std::uint32_t>(clear_val[5] * 255.0f);
            pending_clear_stencil_ = true;
            need_pass_clear = true;
        }

        if (need_pass_clear) {
            end_render_encoder();
            ensure_render_encoder();
        }
    }

    void metal_graphics_driver::draw_rectangle(command &cmd) {
        eka2l1::rect brush_rect;
        unpack_u64_to_2u32(cmd.data_[0], brush_rect.top.x, brush_rect.top.y);
        unpack_u64_to_2u32(cmd.data_[1], brush_rect.size.x, brush_rect.size.y);

        if (brush_rect.size.x == 0) {
            brush_rect.size.x = current_fb_width;
        }
        if (brush_rect.size.y == 0) {
            brush_rect.size.y = current_fb_height;
        }

        if (!ensure_render_encoder() || !brush_vbo_ || !sprite_ibo_) {
            return;
        }

        id<MTLRenderPipelineState> pso = (id<MTLRenderPipelineState>)get_or_create_2d_pso(
            builtin_shader_kind::brush, active_color_pixel_format(),
            active_depth_pixel_format(), active_stencil_pixel_format());
        if (!pso) {
            return;
        }

        glm::mat4 model_matrix = glm::identity<glm::mat4>();
        model_matrix = glm::translate(model_matrix, { static_cast<float>(brush_rect.top.x), static_cast<float>(brush_rect.top.y), 0.0f });
        model_matrix = glm::scale(model_matrix, { static_cast<float>(brush_rect.size.x), static_cast<float>(brush_rect.size.y), 1.0f });

        metal_sprite_uniforms uniforms{};
        std::memcpy(uniforms.proj, glm::value_ptr(projection_matrix), sizeof(uniforms.proj));
        std::memcpy(uniforms.model, glm::value_ptr(model_matrix), sizeof(uniforms.model));
        std::memcpy(uniforms.color, brush_color.elements.data(), sizeof(uniforms.color));

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        id<MTLDepthStencilState> dss = (id<MTLDepthStencilState>)get_or_create_depth_stencil_state(false, false);
        [enc setRenderPipelineState:pso];
        if (dss) [enc setDepthStencilState:dss];
        [enc setCullMode:MTLCullModeNone];
        [enc setVertexBuffer:(id<MTLBuffer>)brush_vbo_ offset:0 atIndex:0];
        [enc setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                        indexCount:6
                         indexType:MTLIndexTypeUInt16
                       indexBuffer:(id<MTLBuffer>)sprite_ibo_
                 indexBufferOffset:0];
    }

    void metal_graphics_driver::draw_line(command &cmd) {
        if (line_style_ == pen_style_none) {
            return;
        }

        eka2l1::point start;
        eka2l1::point end;
        unpack_u64_to_2u32(cmd.data_[0], start.x, start.y);
        unpack_u64_to_2u32(cmd.data_[1], end.x, end.y);

        if (!ensure_render_encoder()) {
            return;
        }

        id<MTLRenderPipelineState> pso = (id<MTLRenderPipelineState>)get_or_create_2d_pso(
            builtin_shader_kind::pen, active_color_pixel_format(),
            active_depth_pixel_format(), active_stencil_pixel_format());
        if (!pso) {
            return;
        }

        const float verts[4] = {
            static_cast<float>(start.x), static_cast<float>(start.y),
            static_cast<float>(end.x), static_cast<float>(end.y)
        };

        glm::mat4 model_matrix = glm::identity<glm::mat4>();
        metal_sprite_uniforms uniforms{};
        std::memcpy(uniforms.proj, glm::value_ptr(projection_matrix), sizeof(uniforms.proj));
        std::memcpy(uniforms.model, glm::value_ptr(model_matrix), sizeof(uniforms.model));
        std::memcpy(uniforms.color, brush_color.elements.data(), sizeof(uniforms.color));

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        id<MTLDepthStencilState> dss = (id<MTLDepthStencilState>)get_or_create_depth_stencil_state(false, false);
        [enc setRenderPipelineState:pso];
        if (dss) [enc setDepthStencilState:dss];
        [enc setCullMode:MTLCullModeNone];
        [enc setVertexBytes:verts length:sizeof(verts) atIndex:0];
        [enc setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:2];
    }

    void metal_graphics_driver::draw_polygon(command &cmd) {
        const std::size_t point_count = static_cast<std::size_t>(cmd.data_[0]);
        eka2l1::point *point_list = reinterpret_cast<eka2l1::point *>(cmd.data_[1]);

        if (!point_list || point_count < 2 || line_style_ == pen_style_none) {
            delete[] point_list;
            return;
        }

        if (!ensure_render_encoder()) {
            delete[] point_list;
            return;
        }

        id<MTLRenderPipelineState> pso = (id<MTLRenderPipelineState>)get_or_create_2d_pso(
            builtin_shader_kind::pen, active_color_pixel_format(),
            active_depth_pixel_format(), active_stencil_pixel_format());
        if (!pso) {
            delete[] point_list;
            return;
        }

        std::vector<float> verts;
        verts.reserve((point_count - 1) * 4);
        for (std::size_t i = 0; i + 1 < point_count; ++i) {
            verts.push_back(static_cast<float>(point_list[i].x));
            verts.push_back(static_cast<float>(point_list[i].y));
            verts.push_back(static_cast<float>(point_list[i + 1].x));
            verts.push_back(static_cast<float>(point_list[i + 1].y));
        }
        delete[] point_list;

        glm::mat4 model_matrix = glm::identity<glm::mat4>();
        metal_sprite_uniforms uniforms{};
        std::memcpy(uniforms.proj, glm::value_ptr(projection_matrix), sizeof(uniforms.proj));
        std::memcpy(uniforms.model, glm::value_ptr(model_matrix), sizeof(uniforms.model));
        std::memcpy(uniforms.color, brush_color.elements.data(), sizeof(uniforms.color));

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        id<MTLDepthStencilState> dss = (id<MTLDepthStencilState>)get_or_create_depth_stencil_state(false, false);
        [enc setRenderPipelineState:pso];
        if (dss) [enc setDepthStencilState:dss];
        [enc setCullMode:MTLCullModeNone];
        [enc setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];

        const std::size_t bytes = verts.size() * sizeof(float);
        if (bytes <= 4096) {
            [enc setVertexBytes:verts.data() length:bytes atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:static_cast<NSUInteger>(verts.size() / 2)];
        } else {
            id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
            id<MTLBuffer> tmp_vbo = [device newBufferWithBytes:verts.data() length:bytes options:MTLResourceStorageModeShared];
            if (tmp_vbo) {
                [enc setVertexBuffer:tmp_vbo offset:0 atIndex:0];
                [enc drawPrimitives:MTLPrimitiveTypeLine vertexStart:0 vertexCount:static_cast<NSUInteger>(verts.size() / 2)];
                [tmp_vbo release];
            }
        }
    }

    void metal_graphics_driver::draw_bitmap(command &cmd) {
        drivers::handle to_draw = static_cast<drivers::handle>(cmd.data_[0]);
        std::uint32_t flags = static_cast<std::uint32_t>(cmd.data_[7] >> 32);

        bitmap *bmp = get_bitmap(to_draw);
        texture *draw_texture = bmp ? bmp->tex.get() : reinterpret_cast<texture *>(get_graphics_object(to_draw));
        if (!draw_texture) {
            LOG_ERROR(DRIVER_GRAPHICS, "Invalid bitmap handle to draw in Metal backend");
            return;
        }

        drivers::handle mask_to_use = static_cast<drivers::handle>(cmd.data_[1]);
        texture *mask_draw_texture = nullptr;
        if (mask_to_use) {
            bitmap *mask_bmp = get_bitmap(mask_to_use);
            mask_draw_texture = mask_bmp ? mask_bmp->tex.get() : reinterpret_cast<texture *>(get_graphics_object(mask_to_use));
            if (!mask_draw_texture) {
                LOG_ERROR(DRIVER_GRAPHICS, "Invalid mask handle in Metal backend");
                return;
            }
        }

        if (!ensure_render_encoder() || !sprite_ibo_) {
            return;
        }

        eka2l1::rect dest_rect;
        unpack_u64_to_2u32(cmd.data_[2], dest_rect.top.x, dest_rect.top.y);
        unpack_u64_to_2u32(cmd.data_[3], dest_rect.size.x, dest_rect.size.y);

        eka2l1::rect source_rect;
        unpack_u64_to_2u32(cmd.data_[4], source_rect.top.x, source_rect.top.y);
        unpack_u64_to_2u32(cmd.data_[5], source_rect.size.x, source_rect.size.y);

        eka2l1::vec2 origin(0, 0);
        unpack_u64_to_2u32(cmd.data_[6], origin.x, origin.y);

        std::uint32_t rot_f32 = static_cast<std::uint32_t>(cmd.data_[7]);
        float rotation = *reinterpret_cast<float *>(&rot_f32);

        metal_sprite_vertex verts[4] = {
            { { 0.0f, 1.0f }, { 0.0f, 1.0f } },
            { { 1.0f, 0.0f }, { 1.0f, 0.0f } },
            { { 0.0f, 0.0f }, { 0.0f, 0.0f } },
            { { 1.0f, 1.0f }, { 1.0f, 1.0f } }
        };

        const bool need_texture_flip = (flags & bitmap_draw_flag_flip) != 0;

        if (!source_rect.empty()) {
            const float texel_width = 1.0f / static_cast<float>(std::max(draw_texture->get_size().x, 1));
            const float texel_height = 1.0f / static_cast<float>(std::max(draw_texture->get_size().y, 1));

            verts[0].uv[0] = source_rect.top.x * texel_width;
            verts[0].uv[1] = (source_rect.top.y + source_rect.size.y) * texel_height;
            verts[1].uv[0] = (source_rect.top.x + source_rect.size.x) * texel_width;
            verts[1].uv[1] = source_rect.top.y * texel_height;
            verts[2].uv[0] = source_rect.top.x * texel_width;
            verts[2].uv[1] = source_rect.top.y * texel_height;
            verts[3].uv[0] = (source_rect.top.x + source_rect.size.x) * texel_width;
            verts[3].uv[1] = (source_rect.top.y + source_rect.size.y) * texel_height;

            if (need_texture_flip) {
                std::swap(verts[0].uv[1], verts[2].uv[1]);
                std::swap(verts[1].uv[1], verts[3].uv[1]);
            }
        } else if (need_texture_flip) {
            verts[0].uv[1] = 0.0f;
            verts[1].uv[1] = 1.0f;
            verts[2].uv[1] = 1.0f;
            verts[3].uv[1] = 0.0f;
        }

        if (source_rect.size.x == 0) {
            source_rect.size.x = draw_texture->get_size().x;
        }
        if (source_rect.size.y == 0) {
            source_rect.size.y = draw_texture->get_size().y;
        }
        if (dest_rect.size.x == 0) {
            dest_rect.size.x = source_rect.size.x;
        }
        if (dest_rect.size.y == 0) {
            dest_rect.size.y = source_rect.size.y;
        }

        glm::mat4 model_matrix = glm::identity<glm::mat4>();
        model_matrix = glm::translate(model_matrix, { static_cast<float>(dest_rect.top.x), static_cast<float>(dest_rect.top.y), 0.0f });
        model_matrix = glm::translate(model_matrix, glm::vec3(static_cast<float>(origin.x), static_cast<float>(origin.y), 0.0f));
        model_matrix = glm::rotate(model_matrix, glm::radians(rotation), glm::vec3(0.0f, 0.0f, 1.0f));
        model_matrix = glm::translate(model_matrix, glm::vec3(static_cast<float>(-origin.x), static_cast<float>(-origin.y), 0.0f));
        model_matrix = glm::scale(model_matrix, glm::vec3(static_cast<float>(dest_rect.size.x), static_cast<float>(dest_rect.size.y), 1.0f));

        metal_sprite_uniforms uniforms{};
        std::memcpy(uniforms.proj, glm::value_ptr(projection_matrix), sizeof(uniforms.proj));
        std::memcpy(uniforms.model, glm::value_ptr(model_matrix), sizeof(uniforms.model));

        if (flags & bitmap_draw_flag_use_brush) {
            std::memcpy(uniforms.color, brush_color.elements.data(), sizeof(uniforms.color));
        } else {
            uniforms.color[0] = 255.0f;
            uniforms.color[1] = 255.0f;
            uniforms.color[2] = 255.0f;
            uniforms.color[3] = 255.0f;
        }

        uniforms.invert_mask = (flags & bitmap_draw_flag_invert_mask) ? 1.0f : 0.0f;
        uniforms.flat_blend = (flags & bitmap_draw_flag_flat_blending) ? 1.0f : 0.0f;

        const builtin_shader_kind kind = mask_draw_texture ? builtin_shader_kind::mask : builtin_shader_kind::sprite;
        id<MTLRenderPipelineState> pso = (id<MTLRenderPipelineState>)get_or_create_2d_pso(
            kind, active_color_pixel_format(),
            active_depth_pixel_format(), active_stencil_pixel_format());
        if (!pso) {
            return;
        }

        auto *mtl_tex = static_cast<metal_texture *>(draw_texture);
        id<MTLTexture> tex0 = (id<MTLTexture>)mtl_tex->native_texture();
        if (!tex0) {
            return;
        }
        id<MTLSamplerState> samp0 = (id<MTLSamplerState>)mtl_tex->get_or_create_sampler(this);

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        id<MTLDepthStencilState> dss = (id<MTLDepthStencilState>)get_or_create_depth_stencil_state(false, false);
        [enc setRenderPipelineState:pso];
        if (dss) [enc setDepthStencilState:dss];
        [enc setCullMode:MTLCullModeNone];
        [enc setVertexBytes:verts length:sizeof(verts) atIndex:0];
        [enc setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc setFragmentTexture:tex0 atIndex:0];
        [enc setFragmentSamplerState:samp0 ? samp0 : (id<MTLSamplerState>)default_sampler_ atIndex:0];

        if (mask_draw_texture) {
            auto *mtl_mask = static_cast<metal_texture *>(mask_draw_texture);
            [enc setFragmentTexture:(id<MTLTexture>)mtl_mask->native_texture() atIndex:1];
        }

        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                        indexCount:6
                         indexType:MTLIndexTypeUInt16
                       indexBuffer:(id<MTLBuffer>)sprite_ibo_
                 indexBufferOffset:0];
    }

    bool metal_graphics_driver::prepare_3d_draw() {
        if (!active_program_ || !active_program_->vertex_function() || !active_program_->fragment_function()) {
            return false;
        }

        // 双面剔除直接跳过绘制
        if (state_.cull_enabled && state_.cull_face == rendering_face::back_and_front) {
            return false;
        }

        if (!ensure_render_encoder()) {
            return false;
        }

        id<MTLRenderPipelineState> pso = (id<MTLRenderPipelineState>)get_or_create_3d_pso();
        if (!pso) {
            return false;
        }

        const bool has_depth = active_depth_pixel_format() != static_cast<std::uint32_t>(MTLPixelFormatInvalid);
        const bool has_stencil = active_stencil_pixel_format() != static_cast<std::uint32_t>(MTLPixelFormatInvalid);
        id<MTLDepthStencilState> dss = (id<MTLDepthStencilState>)get_or_create_depth_stencil_state(has_depth, has_stencil);

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        [enc setRenderPipelineState:pso];
        if (dss) {
            [enc setDepthStencilState:dss];
        }

        [enc setStencilFrontReferenceValue:static_cast<uint32_t>(state_.stencil_front.ref)
                        backReferenceValue:static_cast<uint32_t>(state_.stencil_back.ref)];
        [enc setBlendColorRed:state_.blend_color[0]
                        green:state_.blend_color[1]
                         blue:state_.blend_color[2]
                        alpha:state_.blend_color[3]];

        // SPIRV-Cross 启用 flip_vert_y=true 会翻转屏幕空间绕序，因此此处同步翻转 MTLWinding
        const MTLWinding winding = (state_.front_face == rendering_face_determine_rule::vertices_counter_clockwise)
            ? MTLWindingClockwise
            : MTLWindingCounterClockwise;
        [enc setFrontFacingWinding:winding];

        if (!state_.cull_enabled) {
            [enc setCullMode:MTLCullModeNone];
        } else if (state_.cull_face == rendering_face::front) {
            [enc setCullMode:MTLCullModeFront];
        } else {
            [enc setCullMode:MTLCullModeBack];
        }

        if (state_.polygon_offset_enabled) {
            [enc setDepthBias:state_.depth_bias_constant
                   slopeScale:state_.depth_bias_slope
                        clamp:state_.depth_bias_clamp];
        } else {
            [enc setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];
        }

        // 绑定顶点缓冲
        if (active_input_descriptors_) {
            bool slot_bound[MAX_VBO_SLOTS] = { false };
            for (const auto &d : active_input_descriptors_->descriptors()) {
                if (d.buffer_slot >= 0 && static_cast<std::size_t>(d.buffer_slot) < MAX_VBO_SLOTS && !slot_bound[d.buffer_slot]) {
                    metal_buffer *vbo = vbo_slots_[static_cast<std::size_t>(d.buffer_slot)];
                    if (vbo && vbo->native_buffer()) {
                        [enc setVertexBuffer:(id<MTLBuffer>)vbo->native_buffer() offset:0 atIndex:static_cast<NSUInteger>(d.buffer_slot)];
                        slot_bound[d.buffer_slot] = true;
                    }
                }
            }
        }

        // 绑定 Uniform 缓冲（buffer(24)）
        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
        const auto &vert_ub = active_program_->vertex_uniform_buffer();
        if (!vert_ub.empty()) {
            if (vert_ub.size() <= 4096) {
                [enc setVertexBytes:vert_ub.data() length:vert_ub.size() atIndex:METAL_UNIFORM_BUFFER_SLOT];
            } else {
                id<MTLBuffer> tmp = [device newBufferWithBytes:vert_ub.data() length:vert_ub.size() options:MTLResourceStorageModeShared];
                if (tmp) {
                    [enc setVertexBuffer:tmp offset:0 atIndex:METAL_UNIFORM_BUFFER_SLOT];
                    [tmp release];
                }
            }
        }

        const auto &frag_ub = active_program_->fragment_uniform_buffer();
        if (!frag_ub.empty()) {
            if (frag_ub.size() <= 4096) {
                [enc setFragmentBytes:frag_ub.data() length:frag_ub.size() atIndex:METAL_UNIFORM_BUFFER_SLOT];
            } else {
                id<MTLBuffer> tmp = [device newBufferWithBytes:frag_ub.data() length:frag_ub.size() options:MTLResourceStorageModeShared];
                if (tmp) {
                    [enc setFragmentBuffer:tmp offset:0 atIndex:METAL_UNIFORM_BUFFER_SLOT];
                    [tmp release];
                }
            }
        }

        // 绑定采样器对应的纹理与采样器状态
        for (const auto &u : active_program_->uniforms()) {
            if (!u.is_sampler) {
                continue;
            }
            const int slot = u.bound_texture_slot;
            metal_texture *tex = (slot >= 0 && static_cast<std::size_t>(slot) < MAX_TEXTURE_SLOTS)
                ? bound_textures_[static_cast<std::size_t>(slot)]
                : nullptr;

            id<MTLTexture> mtl_tex = (tex && tex->native_texture())
                ? (id<MTLTexture>)tex->native_texture()
                : (id<MTLTexture>)dummy_white_texture_;
            id<MTLSamplerState> mtl_samp = tex
                ? (id<MTLSamplerState>)tex->get_or_create_sampler(this)
                : (id<MTLSamplerState>)default_sampler_;
            if (!mtl_samp) {
                mtl_samp = (id<MTLSamplerState>)default_sampler_;
            }

            if (u.frag_tex_binding >= 0) {
                [enc setFragmentTexture:mtl_tex atIndex:static_cast<NSUInteger>(u.frag_tex_binding)];
                [enc setFragmentSamplerState:mtl_samp atIndex:static_cast<NSUInteger>(u.frag_tex_binding)];
            }
            if (u.vert_tex_binding >= 0) {
                [enc setVertexTexture:mtl_tex atIndex:static_cast<NSUInteger>(u.vert_tex_binding)];
                [enc setVertexSamplerState:mtl_samp atIndex:static_cast<NSUInteger>(u.vert_tex_binding)];
            }
        }

        return true;
    }

    void metal_graphics_driver::draw_array(command &cmd) {
        graphics_primitive_mode prim_mode = graphics_primitive_mode::triangles;
        std::int32_t first = 0;
        std::int32_t count = 0;
        std::int32_t instance_count = 0;

        unpack_u64_to_2u32(cmd.data_[0], prim_mode, first);
        unpack_u64_to_2u32(cmd.data_[1], count, instance_count);

        if (count <= 0 || !prepare_3d_draw()) {
            return;
        }

        const NSUInteger instances = (instance_count > 0) ? static_cast<NSUInteger>(instance_count) : 1;
        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;

        if (prim_mode == graphics_primitive_mode::triangle_fan) {
            if (count < 3) return;
            std::vector<std::uint32_t> indices;
            indices.reserve(static_cast<std::size_t>(count - 2) * 3);
            for (std::int32_t i = 1; i + 1 < count; ++i) {
                indices.push_back(static_cast<std::uint32_t>(first));
                indices.push_back(static_cast<std::uint32_t>(first + i));
                indices.push_back(static_cast<std::uint32_t>(first + i + 1));
            }
            id<MTLBuffer> tmp_ibo = [device newBufferWithBytes:indices.data()
                                                        length:indices.size() * sizeof(std::uint32_t)
                                                       options:MTLResourceStorageModeShared];
            if (tmp_ibo) {
                [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                                indexCount:static_cast<NSUInteger>(indices.size())
                                 indexType:MTLIndexTypeUInt32
                               indexBuffer:tmp_ibo
                         indexBufferOffset:0
                             instanceCount:instances];
                [tmp_ibo release];
            }
            return;
        }

        if (prim_mode == graphics_primitive_mode::line_loop) {
            if (count < 2) return;
            std::vector<std::uint32_t> indices;
            indices.reserve(static_cast<std::size_t>(count) + 1);
            for (std::int32_t i = 0; i < count; ++i) {
                indices.push_back(static_cast<std::uint32_t>(first + i));
            }
            indices.push_back(static_cast<std::uint32_t>(first));
            id<MTLBuffer> tmp_ibo = [device newBufferWithBytes:indices.data()
                                                        length:indices.size() * sizeof(std::uint32_t)
                                                       options:MTLResourceStorageModeShared];
            if (tmp_ibo) {
                [enc drawIndexedPrimitives:MTLPrimitiveTypeLineStrip
                                indexCount:static_cast<NSUInteger>(indices.size())
                                 indexType:MTLIndexTypeUInt32
                               indexBuffer:tmp_ibo
                         indexBufferOffset:0
                             instanceCount:instances];
                [tmp_ibo release];
            }
            return;
        }

        [enc drawPrimitives:primitive_mode_to_mtl(prim_mode)
                vertexStart:static_cast<NSUInteger>(std::max(first, 0))
                vertexCount:static_cast<NSUInteger>(count)
              instanceCount:instances];
    }

    void metal_graphics_driver::draw_indexed(command &cmd) {
        graphics_primitive_mode prim_mode = graphics_primitive_mode::triangles;
        int count = 0;
        data_format val_type = data_format::word;
        int index_off = 0;
        int vert_off = static_cast<int>(cmd.data_[2]);

        unpack_u64_to_2u32(cmd.data_[0], prim_mode, count);
        unpack_u64_to_2u32(cmd.data_[1], val_type, index_off);

        if (count <= 0 || !active_index_buffer_ || !active_index_buffer_->native_buffer() || !prepare_3d_draw()) {
            return;
        }

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        id<MTLDevice> device = (id<MTLDevice>)mtl_device_;
        id<MTLBuffer> ibo = (id<MTLBuffer>)active_index_buffer_->native_buffer();

        const bool need_cpu_expand = (val_type == data_format::byte) ||
            (prim_mode == graphics_primitive_mode::triangle_fan) ||
            (prim_mode == graphics_primitive_mode::line_loop);

        if (need_cpu_expand) {
            const std::uint8_t *base = static_cast<const std::uint8_t *>([ibo contents]);
            const std::size_t buf_len = static_cast<std::size_t>([ibo length]);
            if (!base || index_off < 0 || static_cast<std::size_t>(index_off) >= buf_len) {
                return;
            }

            std::vector<std::uint32_t> raw_indices;
            raw_indices.reserve(static_cast<std::size_t>(count));

            if (val_type == data_format::byte) {
                const std::size_t avail = std::min<std::size_t>(static_cast<std::size_t>(count), buf_len - static_cast<std::size_t>(index_off));
                for (std::size_t i = 0; i < avail; ++i) {
                    raw_indices.push_back(base[static_cast<std::size_t>(index_off) + i]);
                }
            } else if (val_type == data_format::word) {
                const std::size_t avail = std::min<std::size_t>(static_cast<std::size_t>(count), (buf_len - static_cast<std::size_t>(index_off)) / 2);
                const auto *src = reinterpret_cast<const std::uint16_t *>(base + index_off);
                for (std::size_t i = 0; i < avail; ++i) {
                    raw_indices.push_back(src[i]);
                }
            } else {
                const std::size_t avail = std::min<std::size_t>(static_cast<std::size_t>(count), (buf_len - static_cast<std::size_t>(index_off)) / 4);
                const auto *src = reinterpret_cast<const std::uint32_t *>(base + index_off);
                for (std::size_t i = 0; i < avail; ++i) {
                    raw_indices.push_back(src[i]);
                }
            }

            std::vector<std::uint32_t> expanded;
            MTLPrimitiveType out_prim = primitive_mode_to_mtl(prim_mode);

            if (prim_mode == graphics_primitive_mode::triangle_fan) {
                if (raw_indices.size() < 3) return;
                out_prim = MTLPrimitiveTypeTriangle;
                expanded.reserve((raw_indices.size() - 2) * 3);
                for (std::size_t i = 1; i + 1 < raw_indices.size(); ++i) {
                    expanded.push_back(raw_indices[0]);
                    expanded.push_back(raw_indices[i]);
                    expanded.push_back(raw_indices[i + 1]);
                }
            } else if (prim_mode == graphics_primitive_mode::line_loop) {
                if (raw_indices.size() < 2) return;
                out_prim = MTLPrimitiveTypeLineStrip;
                expanded = std::move(raw_indices);
                expanded.push_back(expanded[0]);
            } else {
                expanded = std::move(raw_indices);
            }

            if (expanded.empty()) return;

            id<MTLBuffer> tmp_ibo = [device newBufferWithBytes:expanded.data()
                                                        length:expanded.size() * sizeof(std::uint32_t)
                                                       options:MTLResourceStorageModeShared];
            if (tmp_ibo) {
                [enc drawIndexedPrimitives:out_prim
                                indexCount:static_cast<NSUInteger>(expanded.size())
                                 indexType:MTLIndexTypeUInt32
                               indexBuffer:tmp_ibo
                         indexBufferOffset:0
                             instanceCount:1
                                baseVertex:static_cast<NSInteger>(vert_off)
                              baseInstance:0];
                [tmp_ibo release];
            }
            return;
        }

        const MTLIndexType idx_type = (val_type == data_format::word) ? MTLIndexTypeUInt16 : MTLIndexTypeUInt32;
        [enc drawIndexedPrimitives:primitive_mode_to_mtl(prim_mode)
                        indexCount:static_cast<NSUInteger>(count)
                         indexType:idx_type
                       indexBuffer:ibo
                 indexBufferOffset:static_cast<NSUInteger>(std::max(index_off, 0))
                     instanceCount:1
                        baseVertex:static_cast<NSInteger>(vert_off)
                      baseInstance:0];
    }

    void metal_graphics_driver::set_uniform(command &cmd) {
        drivers::shader_var_type var_type = shader_var_type::real;
        int binding = 0;
        unpack_u64_to_2u32(cmd.data_[0], binding, var_type);

        std::uint8_t *data = reinterpret_cast<std::uint8_t *>(cmd.data_[1]);
        const std::size_t byte_size = static_cast<std::size_t>(cmd.data_[2]);

        if (active_program_ && data) {
            active_program_->set_uniform(binding, var_type, data, byte_size);
        }

        delete[] data;
    }

    void metal_graphics_driver::set_texture_for_shader(command &cmd) {
        std::int32_t texture_slot = 0;
        std::int32_t shader_binding = 0;
        unpack_u64_to_2u32(cmd.data_[0], texture_slot, shader_binding);

        if (active_program_) {
            active_program_->set_texture_slot(shader_binding, texture_slot);
        }
    }

    void metal_graphics_driver::bind_vertex_buffers(command &cmd) {
        drivers::handle *arr = reinterpret_cast<drivers::handle *>(cmd.data_[0]);
        std::uint32_t starting_slot = 0;
        std::uint32_t count = 0;
        unpack_u64_to_2u32(cmd.data_[1], starting_slot, count);

        if (arr) {
            for (std::uint32_t i = 0; i < count; ++i) {
                if (starting_slot + i >= MAX_VBO_SLOTS) {
                    break;
                }
                vbo_slots_[starting_slot + i] = reinterpret_cast<metal_buffer *>(get_graphics_object(arr[i]));
            }
            delete[] arr;
        }
    }

    void metal_graphics_driver::bind_index_buffer(command &cmd) {
        const drivers::handle h = static_cast<drivers::handle>(cmd.data_[0]);
        active_index_buffer_ = reinterpret_cast<metal_buffer *>(get_graphics_object(h));
    }

    void metal_graphics_driver::bind_input_descriptor(command &cmd) {
        const drivers::handle h = static_cast<drivers::handle>(cmd.data_[0]);
        active_input_descriptors_ = reinterpret_cast<input_descriptors_metal *>(get_graphics_object(h));
    }

    void metal_graphics_driver::clip_rect(command &cmd) {
        unpack_u64_to_2u32(cmd.data_[0], state_.scissor_rect.top.x, state_.scissor_rect.top.y);
        unpack_u64_to_2u32(cmd.data_[1], state_.scissor_rect.size.x, state_.scissor_rect.size.y);
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::clip_region(command &cmd) {
        const std::size_t rect_count = static_cast<std::size_t>(cmd.data_[0]);
        eka2l1::rect *to_clip_rects = reinterpret_cast<eka2l1::rect *>(cmd.data_[1]);

        float scale = 1.0f;
        float temp = 0.0f;
        unpack_to_two_floats(cmd.data_[2], scale, temp);

        if (!to_clip_rects || rect_count == 0) {
            delete[] to_clip_rects;
            state_.scissor_enabled = false;
            apply_viewport_and_scissor();
            return;
        }

        eka2l1::rect bounds = to_clip_rects[0];
        for (std::size_t i = 1; i < rect_count; ++i) {
            if (!to_clip_rects[i].valid()) {
                continue;
            }
            const int min_x = std::min(bounds.top.x, to_clip_rects[i].top.x);
            const int min_y = std::min(bounds.top.y, to_clip_rects[i].top.y);
            const int max_x = std::max(bounds.top.x + bounds.size.x, to_clip_rects[i].top.x + to_clip_rects[i].size.x);
            const int max_y = std::max(bounds.top.y + bounds.size.y, to_clip_rects[i].top.y + to_clip_rects[i].size.y);
            bounds.top = { min_x, min_y };
            bounds.size = eka2l1::object_size(max_x - min_x, max_y - min_y);
        }
        delete[] to_clip_rects;

        if (scale > 0.0f && scale != 1.0f) {
            bounds.top.x = static_cast<int>(bounds.top.x * scale);
            bounds.top.y = static_cast<int>(bounds.top.y * scale);
            bounds.size.x = static_cast<int>(bounds.size.x * scale);
            bounds.size.y = static_cast<int>(bounds.size.y * scale);
        }

        state_.scissor_enabled = true;
        state_.scissor_rect = bounds;
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::set_viewport(const eka2l1::rect &viewport) {
        shared_graphics_driver::set_viewport(viewport);
        state_.viewport_rect = viewport;
        state_.viewport_valid = true;
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::set_viewport_cmd(command &cmd) {
        eka2l1::rect vp;
        unpack_u64_to_2u32(cmd.data_[0], vp.top.x, vp.top.y);
        unpack_u64_to_2u32(cmd.data_[1], vp.size.x, vp.size.y);
        set_viewport(vp);
    }

    void metal_graphics_driver::set_feature(command &cmd) {
        drivers::graphics_feature feat = drivers::graphics_feature::blend;
        bool enabled = false;
        unpack_u64_to_2u32(cmd.data_[0], feat, enabled);

        switch (feat) {
        case graphics_feature::blend:
            state_.blend_enabled = enabled;
            break;
        case graphics_feature::clipping:
            state_.scissor_enabled = enabled;
            apply_viewport_and_scissor();
            break;
        case graphics_feature::cull:
            state_.cull_enabled = enabled;
            break;
        case graphics_feature::depth_test:
            state_.depth_test_enabled = enabled;
            break;
        case graphics_feature::stencil_test:
            state_.stencil_test_enabled = enabled;
            break;
        case graphics_feature::polygon_offset_fill:
            state_.polygon_offset_enabled = enabled;
            break;
        default:
            break;
        }
    }

    void metal_graphics_driver::blend_formula(command &cmd) {
        unpack_u64_to_2u32(cmd.data_[0], state_.blend_eq_rgb, state_.blend_eq_alpha);
        unpack_u64_to_2u32(cmd.data_[1], state_.blend_src_rgb, state_.blend_dst_rgb);
        unpack_u64_to_2u32(cmd.data_[2], state_.blend_src_alpha, state_.blend_dst_alpha);
    }

    void metal_graphics_driver::set_blend_colour(command &cmd) {
        unpack_to_two_floats(cmd.data_[0], state_.blend_color[0], state_.blend_color[1]);
        unpack_to_two_floats(cmd.data_[1], state_.blend_color[2], state_.blend_color[3]);
    }

    void metal_graphics_driver::set_color_mask(command &cmd) {
        state_.color_mask = static_cast<std::uint8_t>(cmd.data_[0] & 0xF);
    }

    void metal_graphics_driver::set_cull_face(command &cmd) {
        state_.cull_face = static_cast<rendering_face>(cmd.data_[0]);
    }

    void metal_graphics_driver::set_front_face_rule(command &cmd) {
        state_.front_face = static_cast<rendering_face_determine_rule>(cmd.data_[0]);
    }

    void metal_graphics_driver::set_depth_func(command &cmd) {
        state_.depth_func = static_cast<condition_func>(cmd.data_[0]);
    }

    void metal_graphics_driver::set_depth_mask(command &cmd) {
        state_.depth_write_enabled = (cmd.data_[0] != 0);
    }

    void metal_graphics_driver::set_depth_bias(command &cmd) {
        float temp = 0.0f;
        unpack_to_two_floats(cmd.data_[0], state_.depth_bias_constant, state_.depth_bias_slope);
        unpack_to_two_floats(cmd.data_[1], state_.depth_bias_clamp, temp);
    }

    void metal_graphics_driver::set_depth_range(command &cmd) {
        unpack_to_two_floats(cmd.data_[0], state_.depth_range_min, state_.depth_range_max);
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::set_stencil_action(command &cmd) {
        rendering_face face = rendering_face::back_and_front;
        stencil_action sfail = stencil_action::keep;
        stencil_action dpfail = stencil_action::keep;
        stencil_action dppass = stencil_action::keep;

        unpack_u64_to_2u32(cmd.data_[0], face, sfail);
        unpack_u64_to_2u32(cmd.data_[1], dpfail, dppass);

        auto apply = [&](stencil_face_state &f) {
            f.sfail = sfail;
            f.dpfail = dpfail;
            f.dppass = dppass;
        };

        if (face == rendering_face::front || face == rendering_face::back_and_front) {
            apply(state_.stencil_front);
        }
        if (face == rendering_face::back || face == rendering_face::back_and_front) {
            apply(state_.stencil_back);
        }
    }

    void metal_graphics_driver::set_stencil_pass_condition(command &cmd) {
        rendering_face face = rendering_face::back_and_front;
        condition_func pass_func = condition_func::always;
        std::int32_t ref_val = 0;
        std::uint32_t mask = 0xFF;

        unpack_u64_to_2u32(cmd.data_[0], face, pass_func);
        unpack_u64_to_2u32(cmd.data_[1], ref_val, mask);

        auto apply = [&](stencil_face_state &f) {
            f.func = pass_func;
            f.ref = ref_val;
            f.read_mask = mask;
        };

        if (face == rendering_face::front || face == rendering_face::back_and_front) {
            apply(state_.stencil_front);
        }
        if (face == rendering_face::back || face == rendering_face::back_and_front) {
            apply(state_.stencil_back);
        }
    }

    void metal_graphics_driver::set_stencil_mask(command &cmd) {
        rendering_face face = rendering_face::back_and_front;
        std::uint32_t write_mask = 0xFF;
        unpack_u64_to_2u32(cmd.data_[0], face, write_mask);

        if (face == rendering_face::front || face == rendering_face::back_and_front) {
            state_.stencil_front.write_mask = write_mask;
        }
        if (face == rendering_face::back || face == rendering_face::back_and_front) {
            state_.stencil_back.write_mask = write_mask;
        }
    }

    void metal_graphics_driver::set_texture_anisotrophy(command &cmd) {
        const drivers::handle h = static_cast<drivers::handle>(cmd.data_[0]);
        float max_ani = 1.0f;
        float temp = 0.0f;
        unpack_to_two_floats(cmd.data_[1], max_ani, temp);

        texture *texobj = nullptr;
        if (h & HANDLE_BITMAP) {
            bitmap *b = get_bitmap(h);
            if (b) texobj = b->tex.get();
        } else {
            texobj = reinterpret_cast<texture *>(get_graphics_object(h));
        }

        if (auto *mtex = dynamic_cast<metal_texture *>(texobj)) {
            mtex->set_max_anisotropy(max_ani);
        }
    }

    void metal_graphics_driver::set_point_size(command &cmd) {
        point_size_ = static_cast<float>(static_cast<std::uint8_t>(cmd.data_[0]));
    }

    void metal_graphics_driver::set_pen_style(command &cmd) {
        line_style_ = static_cast<pen_style>(cmd.data_[0]);
    }

    void metal_graphics_driver::save_state() {
        backup_state_ = state_;
    }

    void metal_graphics_driver::restore_state() {
        state_ = backup_state_;
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::bind_framebuffer(command &cmd) {
        const drivers::handle h = static_cast<drivers::handle>(cmd.data_[0]);
        if (h == 0) {
            bind_swapchain_framebuf();
        } else {
            auto *fb = reinterpret_cast<metal_framebuffer *>(get_graphics_object(h));
            set_active_framebuffer(fb);
        }
    }

    void metal_graphics_driver::read_framebuffer(command &cmd) {
        flush_and_wait();

        const drivers::handle h = static_cast<drivers::handle>(cmd.data_[0]);
        metal_framebuffer *fb = nullptr;
        if (h != 0) {
            fb = reinterpret_cast<metal_framebuffer *>(get_graphics_object(h));
        } else {
            fb = active_framebuffer_;
        }

        const texture_format fmt = static_cast<texture_format>(static_cast<std::uint32_t>(cmd.data_[1]));
        const texture_data_type dtype = static_cast<texture_data_type>(static_cast<std::uint32_t>(cmd.data_[1] >> 32));
        std::int32_t x = 0, y = 0, w = 0, h_px = 0;
        unpack_u64_to_2u32(cmd.data_[2], x, y);
        unpack_u64_to_2u32(cmd.data_[3], w, h_px);
        std::uint8_t *dest = reinterpret_cast<std::uint8_t *>(cmd.data_[4]);

        if (!fb || !dest || w <= 0 || h_px <= 0) {
            finish(cmd.status_, -1);
            return;
        }

        const auto &colors = fb->get_color_buffers();
        if (colors.empty() || !colors[0]) {
            finish(cmd.status_, -1);
            return;
        }

        id<MTLTexture> tex = (id<MTLTexture>)reinterpret_cast<void *>(colors[0]->driver_handle());
        if (!tex || x < 0 || y < 0 || static_cast<NSUInteger>(x + w) > tex.width || static_cast<NSUInteger>(y + h_px) > tex.height) {
            finish(cmd.status_, -1);
            return;
        }

        std::vector<std::uint8_t> rgba(static_cast<std::size_t>(w) * static_cast<std::size_t>(h_px) * 4);
        [tex getBytes:rgba.data()
          bytesPerRow:static_cast<NSUInteger>(w) * 4
           fromRegion:MTLRegionMake2D(static_cast<NSUInteger>(x), static_cast<NSUInteger>(y), static_cast<NSUInteger>(w), static_cast<NSUInteger>(h_px))
          mipmapLevel:0];

        const bool tex_is_bgra = (tex.pixelFormat == MTLPixelFormatBGRA8Unorm);
        const std::size_t pixel_count = static_cast<std::size_t>(w) * static_cast<std::size_t>(h_px);

        if (dtype == texture_data_type::ubyte && (fmt == texture_format::rgba || fmt == texture_format::bgra)) {
            const bool want_bgra = (fmt == texture_format::bgra);
            if (tex_is_bgra == want_bgra) {
                std::memcpy(dest, rgba.data(), rgba.size());
            } else {
                for (std::size_t i = 0; i < pixel_count; ++i) {
                    dest[i * 4 + 0] = rgba[i * 4 + 2];
                    dest[i * 4 + 1] = rgba[i * 4 + 1];
                    dest[i * 4 + 2] = rgba[i * 4 + 0];
                    dest[i * 4 + 3] = rgba[i * 4 + 3];
                }
            }
        } else if (dtype == texture_data_type::ubyte && fmt == texture_format::rgb) {
            for (std::size_t i = 0; i < pixel_count; ++i) {
                dest[i * 3 + 0] = tex_is_bgra ? rgba[i * 4 + 2] : rgba[i * 4 + 0];
                dest[i * 3 + 1] = rgba[i * 4 + 1];
                dest[i * 3 + 2] = tex_is_bgra ? rgba[i * 4 + 0] : rgba[i * 4 + 2];
            }
        } else if (dtype == texture_data_type::ushort_5_6_5) {
            auto *dst16 = reinterpret_cast<std::uint16_t *>(dest);
            for (std::size_t i = 0; i < pixel_count; ++i) {
                const std::uint8_t r = tex_is_bgra ? rgba[i * 4 + 2] : rgba[i * 4 + 0];
                const std::uint8_t g = rgba[i * 4 + 1];
                const std::uint8_t b = tex_is_bgra ? rgba[i * 4 + 0] : rgba[i * 4 + 2];
                dst16[i] = static_cast<std::uint16_t>(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
            }
        } else if (dtype == texture_data_type::ushort_4_4_4_4) {
            auto *dst16 = reinterpret_cast<std::uint16_t *>(dest);
            for (std::size_t i = 0; i < pixel_count; ++i) {
                const std::uint8_t r = tex_is_bgra ? rgba[i * 4 + 2] : rgba[i * 4 + 0];
                const std::uint8_t g = rgba[i * 4 + 1];
                const std::uint8_t b = tex_is_bgra ? rgba[i * 4 + 0] : rgba[i * 4 + 2];
                const std::uint8_t a = rgba[i * 4 + 3];
                dst16[i] = static_cast<std::uint16_t>(((r >> 4) << 12) | ((g >> 4) << 8) | ((b >> 4) << 4) | (a >> 4));
            }
        } else {
            std::memcpy(dest, rgba.data(), rgba.size());
        }

        finish(cmd.status_, 0);
    }

    void metal_graphics_driver::copy_framebuffer_to_texture(command &cmd) {
        auto *dst_tex = reinterpret_cast<metal_texture *>(get_graphics_object(cmd.data_[1]));
        if (!dst_tex || !dst_tex->native_texture()) {
            return;
        }

        flush_and_wait();

        const auto source = cmd.data_[0];
        metal_framebuffer *fb = nullptr;
        if (source & HANDLE_BITMAP) {
            auto *bmp = get_bitmap(source);
            if (!bmp) return;
            if (!bmp->fb) bmp->init_fb(this);
            fb = static_cast<metal_framebuffer *>(bmp->fb.get());
        } else if (source) {
            fb = reinterpret_cast<metal_framebuffer *>(get_graphics_object(source));
        } else {
            fb = active_framebuffer_;
        }

        if (!fb || fb->get_color_buffers().empty() || !fb->get_color_buffers()[0]) {
            return;
        }

        id<MTLTexture> src_mtl = (id<MTLTexture>)reinterpret_cast<void *>(fb->get_color_buffers()[0]->driver_handle());
        if (!src_mtl) {
            return;
        }

        std::int32_t dimension = 2, level = 0, x = 0, y = 0, width = 0, height = 0, dx = 0, dy = 0, dw = 0, dh = 0;
        unpack_u64_to_2u32(cmd.data_[2], dimension, level);
        unpack_u64_to_2u32(cmd.data_[3], x, y);
        unpack_u64_to_2u32(cmd.data_[4], width, height);
        unpack_u64_to_2u32(cmd.data_[5], dx, dy);
        unpack_u64_to_2u32(cmd.data_[6], dw, dh);

        if (width <= 0 || height <= 0 || dw <= 0 || dh <= 0) {
            return;
        }
        if (x < 0 || y < 0 || static_cast<NSUInteger>(x + width) > src_mtl.width || static_cast<NSUInteger>(y + height) > src_mtl.height) {
            return;
        }

        std::vector<std::uint8_t> pixels(static_cast<std::size_t>(width) * static_cast<std::size_t>(height) * 4);
        [src_mtl getBytes:pixels.data()
              bytesPerRow:static_cast<NSUInteger>(width) * 4
               fromRegion:MTLRegionMake2D(static_cast<NSUInteger>(x), static_cast<NSUInteger>(y), static_cast<NSUInteger>(width), static_cast<NSUInteger>(height))
              mipmapLevel:0];

        const bool src_is_bgra = (src_mtl.pixelFormat == MTLPixelFormatBGRA8Unorm);

        if (cmd.data_[7]) {
            const bool luminance_alpha = (dst_tex->get_format() == texture_format::rg8);
            const std::size_t comps = luminance_alpha ? 2 : 1;
            std::vector<std::uint8_t> converted(static_cast<std::size_t>(dw) * static_cast<std::size_t>(dh) * comps);
            for (int row = 0; row < dh; ++row) {
                for (int col = 0; col < dw; ++col) {
                    const std::size_t sidx = (static_cast<std::size_t>((2 * row + 1) * height / (2 * dh)) * static_cast<std::size_t>(width)
                        + static_cast<std::size_t>((2 * col + 1) * width / (2 * dw))) * 4;
                    const std::size_t didx = (static_cast<std::size_t>(row) * static_cast<std::size_t>(dw) + static_cast<std::size_t>(col)) * comps;
                    if (luminance_alpha) {
                        converted[didx] = src_is_bgra ? pixels[sidx + 2] : pixels[sidx + 0];
                    }
                    converted[didx + comps - 1] = pixels[sidx + 3];
                }
            }
            dst_tex->update_data(this, level, vec3(dx, dy, 0), vec3(dw, dh, 1), 0,
                luminance_alpha ? texture_format::rg : texture_format::r, texture_data_type::ubyte,
                converted.data(), converted.size(), 1);
            return;
        }

        std::vector<std::uint8_t> resized(static_cast<std::size_t>(dw) * static_cast<std::size_t>(dh) * 4);
        for (int row = 0; row < dh; ++row) {
            for (int col = 0; col < dw; ++col) {
                const std::size_t sidx = (static_cast<std::size_t>((2 * row + 1) * height / (2 * dh)) * static_cast<std::size_t>(width)
                    + static_cast<std::size_t>((2 * col + 1) * width / (2 * dw))) * 4;
                const std::size_t didx = (static_cast<std::size_t>(row) * static_cast<std::size_t>(dw) + static_cast<std::size_t>(col)) * 4;
                resized[didx + 0] = src_is_bgra ? pixels[sidx + 2] : pixels[sidx + 0];
                resized[didx + 1] = pixels[sidx + 1];
                resized[didx + 2] = src_is_bgra ? pixels[sidx + 0] : pixels[sidx + 2];
                resized[didx + 3] = pixels[sidx + 3];
            }
        }
        dst_tex->update_data(this, level, vec3(dx, dy, 0), vec3(dw, dh, 1), 0,
            texture_format::rgba, texture_data_type::ubyte, resized.data(), resized.size(), 1);
    }

    void metal_graphics_driver::display(command &cmd) {
        end_render_encoder();

        if (current_command_buffer_) {
            id<MTLCommandBuffer> cmd_buf = (id<MTLCommandBuffer>)current_command_buffer_;
            if (current_drawable_) {
                [cmd_buf presentDrawable:(id<CAMetalDrawable>)current_drawable_];
                [(id<CAMetalDrawable>)current_drawable_ release];
                current_drawable_ = nullptr;
            }

            [cmd_buf commit];
            [cmd_buf release];
            current_command_buffer_ = nullptr;
        }

        if (disp_hook_) {
            disp_hook_();
        }
        finish(cmd.status_, 0);
    }

    void metal_graphics_driver::submit_command_list(command_list &list) {
        if ((list.size_ == 0) || !list.base_ || should_stop_) {
            if (list.base_) {
                delete[] list.base_;
            }
            return;
        }
        list_queue_.push(list);
    }

    void metal_graphics_driver::dispatch(command &cmd) {
        switch (cmd.opcode_) {
        case graphics_driver_clear:
            clear(cmd);
            break;
        case graphics_driver_draw_bitmap:
            draw_bitmap(cmd);
            break;
        case graphics_driver_draw_rectangle:
            draw_rectangle(cmd);
            break;
        case graphics_driver_draw_line:
            draw_line(cmd);
            break;
        case graphics_driver_draw_polygon:
            draw_polygon(cmd);
            break;
        case graphics_driver_draw_indexed:
            draw_indexed(cmd);
            break;
        case graphics_driver_draw_array:
            draw_array(cmd);
            break;
        case graphics_driver_set_uniform:
            set_uniform(cmd);
            break;
        case graphics_driver_set_texture_for_shader:
            set_texture_for_shader(cmd);
            break;
        case graphics_driver_bind_vertex_buffers:
            bind_vertex_buffers(cmd);
            break;
        case graphics_driver_bind_index_buffer:
            bind_index_buffer(cmd);
            break;
        case graphics_driver_bind_input_descriptor:
            bind_input_descriptor(cmd);
            break;
        case graphics_driver_clip_rect:
        case graphics_driver_clip_bitmap_rect:
            clip_rect(cmd);
            break;
        case graphics_driver_clip_region:
            clip_region(cmd);
            break;
        case graphics_driver_set_viewport:
        case graphics_driver_set_bitmap_viewport:
            set_viewport_cmd(cmd);
            break;
        case graphics_driver_set_feature:
            set_feature(cmd);
            break;
        case graphics_driver_blend_formula:
            blend_formula(cmd);
            break;
        case graphics_driver_set_blend_colour:
            set_blend_colour(cmd);
            break;
        case graphics_driver_set_color_mask:
            set_color_mask(cmd);
            break;
        case graphics_driver_cull_face:
            set_cull_face(cmd);
            break;
        case graphics_driver_set_front_face_rule:
            set_front_face_rule(cmd);
            break;
        case graphics_driver_set_depth_func:
        case graphics_driver_depth_pass_condition:
            set_depth_func(cmd);
            break;
        case graphics_driver_depth_set_mask:
            set_depth_mask(cmd);
            break;
        case graphics_driver_set_depth_bias:
            set_depth_bias(cmd);
            break;
        case graphics_driver_set_depth_range:
            set_depth_range(cmd);
            break;
        case graphics_driver_stencil_set_action:
            set_stencil_action(cmd);
            break;
        case graphics_driver_stencil_pass_condition:
            set_stencil_pass_condition(cmd);
            break;
        case graphics_driver_stencil_set_mask:
            set_stencil_mask(cmd);
            break;
        case graphics_driver_set_texture_anisotrophy:
            set_texture_anisotrophy(cmd);
            break;
        case graphics_driver_set_point_size:
            set_point_size(cmd);
            break;
        case graphics_driver_set_pen_style:
            set_pen_style(cmd);
            break;
        case graphics_driver_set_line_width:
            break;
        case graphics_driver_backup_state:
            save_state();
            break;
        case graphics_driver_restore_state:
            restore_state();
            break;
        case graphics_driver_bind_framebuffer:
            bind_framebuffer(cmd);
            break;
        case graphics_driver_read_framebuffer:
            read_framebuffer(cmd);
            break;
        case graphics_driver_copy_framebuffer_to_texture:
            copy_framebuffer_to_texture(cmd);
            break;
        case graphics_driver_display:
            display(cmd);
            break;
        case graphics_driver_destroy_object: {
            const drivers::handle h = static_cast<drivers::handle>(cmd.data_[0]);
            graphics_object *obj = get_graphics_object(h);
            if (obj) {
                if (obj == active_program_) active_program_ = nullptr;
                if (obj == active_input_descriptors_) active_input_descriptors_ = nullptr;
                if (obj == active_index_buffer_) active_index_buffer_ = nullptr;
                if (obj == active_framebuffer_) {
                    end_render_encoder();
                    active_framebuffer_ = nullptr;
                }
                for (auto &slot : vbo_slots_) {
                    if (slot == obj) slot = nullptr;
                }
                for (auto &slot : bound_textures_) {
                    if (slot == obj) slot = nullptr;
                }
            }
            shared_graphics_driver::dispatch(cmd);
            break;
        }
        default:
            shared_graphics_driver::dispatch(cmd);
            break;
        }
    }

    void metal_graphics_driver::run() {
        while (!should_stop_) {
            std::optional<command_list> list = list_queue_.pop();
            if (!list) {
                if (!should_stop_) {
                    LOG_ERROR(DRIVER_GRAPHICS, "Corrupted graphics command list! Emulation halt.");
                }
                break;
            }

            @autoreleasepool {
                for (std::size_t i = 0; i < list->size_; i++) {
                    dispatch(list->base_[i]);
                }
            }

            delete[] list->base_;
        }
    }

    void metal_graphics_driver::abort() {
        list_queue_.abort();
        should_stop_ = true;
        cond_.notify_all();
    }

    void metal_graphics_driver::update_surface(void *new_surface_set) {
        new_surface_ = new_surface_set;
        surface_update_needed_ = true;
    }

    void metal_graphics_driver::update_surface_size(const eka2l1::vec2 &size) {
        new_surface_size_ = size;
    }

    void metal_graphics_driver::wait_for(int *status) {
        if (should_stop_) {
            return;
        }
        driver::wait_for(status);
    }

    void metal_graphics_driver::set_upscale_shader(const std::string &name) {
        active_upscale_shader_ = name.empty() ? "Default" : name;
    }

    std::string metal_graphics_driver::get_active_upscale_shader() const {
        return active_upscale_shader_;
    }

    bool metal_graphics_driver::support_extension(const graphics_driver_extension ext) {
        switch (ext) {
        case graphics_driver_extension_anisotrophy_filtering:
        case graphics_driver_extension_float_precision_qualifier:
            return true;
#ifdef EKA2L1_METAL_HAS_SPIRV_CROSS
        case graphics_driver_extension_glsl_es_100:
            return true;
#endif
        default:
            return false;
        }
    }

    bool metal_graphics_driver::query_extension_value(const graphics_driver_extension_query query, void *data_ptr) {
        if (!data_ptr) {
            return false;
        }

        switch (query) {
        case graphics_driver_extension_query_point_size_range: {
            float *range = reinterpret_cast<float *>(data_ptr);
            range[0] = 1.0f;
            range[1] = 511.0f;
            return true;
        }
        case graphics_driver_extension_query_max_texture_max_anisotrophy: {
            *reinterpret_cast<float *>(data_ptr) = 16.0f;
            return true;
        }
        default:
            return false;
        }
    }
}
