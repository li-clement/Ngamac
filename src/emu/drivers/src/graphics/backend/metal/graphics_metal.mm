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
#include <cstring>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/type_ptr.hpp>

namespace eka2l1::drivers {
    static constexpr NSUInteger METAL_MAX_IN_FLIGHT_FRAMES = 3;

    // 2D 精灵与遮罩内置 Metal 着色器源码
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

    static id<MTLRenderPipelineState> build_2d_pso(id<MTLDevice> device, id<MTLLibrary> lib, NSString *vert_name,
        NSString *frag_name, MTLPixelFormat color_fmt, bool has_texcoord) {
        id<MTLFunction> vf = [lib newFunctionWithName:vert_name];
        id<MTLFunction> ff = [lib newFunctionWithName:frag_name];
        if (!vf || !ff) {
            [vf release];
            [ff release];
            return nil;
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
        pdesc.colorAttachments[0].pixelFormat = color_fmt;
        pdesc.colorAttachments[0].blendingEnabled = YES;
        pdesc.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        pdesc.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
        pdesc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        pdesc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        pdesc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        pdesc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;

        NSError *err = nil;
        id<MTLRenderPipelineState> pso = [device newRenderPipelineStateWithDescriptor:pdesc error:&err];
        if (!pso && err) {
            LOG_ERROR(DRIVER_GRAPHICS, "Failed to build Metal 2D PSO ({}/{}): {}", [vert_name UTF8String],
                [frag_name UTF8String], [[err localizedDescription] UTF8String]);
        }

        [pdesc release];
        [vdesc release];
        [vf release];
        [ff release];
        return pso;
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

#if TARGET_OS_IPHONE
        max_texture_size_ = 4096;
#else
        max_texture_size_ = [device supportsFamily:MTLGPUFamilyApple1] ? 16384 : 8192;
#endif

        if (info.render_surface) {
            attach_layer_to_surface(info.render_surface);
        }

        if (info.surface_width > 0 && info.surface_height > 0) {
            new_surface_size_ = eka2l1::vec2(static_cast<int>(info.surface_width), static_cast<int>(info.surface_height));
            current_fb_width = static_cast<int>(info.surface_width);
            current_fb_height = static_cast<int>(info.surface_height);
            swapchain_size = new_surface_size_;
        }

        do_init();
    }

    metal_graphics_driver::~metal_graphics_driver() {
        end_render_encoder();
        if (current_drawable_) {
            [(id<CAMetalDrawable>)current_drawable_ release];
            current_drawable_ = nullptr;
        }
        if (current_command_buffer_) {
            [(id<MTLCommandBuffer>)current_command_buffer_ release];
            current_command_buffer_ = nullptr;
        }

        bmp_textures.clear();
        graphic_objects.clear();

        auto release_obj = [](void *&ptr) {
            if (ptr) {
                [(id)ptr release];
                ptr = nullptr;
            }
        };

        release_obj(sprite_pso_bgra_);
        release_obj(sprite_pso_rgba_);
        release_obj(brush_pso_bgra_);
        release_obj(brush_pso_rgba_);
        release_obj(mask_pso_bgra_);
        release_obj(mask_pso_rgba_);
        release_obj(default_sampler_);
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

#if TARGET_OS_IPHONE
        UIView *view = (UIView *)surface;
        dispatch_block_t block = ^{
            if ([view.layer isKindOfClass:[CAMetalLayer class]]) {
                configure_layer((CAMetalLayer *)view.layer);
            } else {
                CAMetalLayer *layer = [CAMetalLayer layer];
                layer.frame = view.bounds;
                layer.contentsScale = view.contentScaleFactor;
                [view.layer addSublayer:layer];
                configure_layer(layer);
            }
        };
#else
        NSView *view = (NSView *)surface;
        dispatch_block_t block = ^{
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
        };
#endif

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

        sprite_pso_bgra_ = (void *)build_2d_pso(device, lib, @"sprite_vertex", @"sprite_fragment", MTLPixelFormatBGRA8Unorm, true);
        sprite_pso_rgba_ = (void *)build_2d_pso(device, lib, @"sprite_vertex", @"sprite_fragment", MTLPixelFormatRGBA8Unorm, true);
        brush_pso_bgra_ = (void *)build_2d_pso(device, lib, @"brush_vertex", @"brush_fragment", MTLPixelFormatBGRA8Unorm, false);
        brush_pso_rgba_ = (void *)build_2d_pso(device, lib, @"brush_vertex", @"brush_fragment", MTLPixelFormatRGBA8Unorm, false);
        mask_pso_bgra_ = (void *)build_2d_pso(device, lib, @"sprite_vertex", @"mask_fragment", MTLPixelFormatBGRA8Unorm, true);
        mask_pso_rgba_ = (void *)build_2d_pso(device, lib, @"sprite_vertex", @"mask_fragment", MTLPixelFormatRGBA8Unorm, true);
        [lib release];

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
        [cmd_buf addCompletedHandler:^(id<MTLCommandBuffer> /*cb*/) {
            if (sem) {
                dispatch_semaphore_signal(sem);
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
                if (tex) {
                    rpd.colorAttachments[0].texture = tex;
                    rpd.colorAttachments[0].loadAction = pending_clear_ ? MTLLoadActionClear : MTLLoadActionLoad;
                    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                    rpd.colorAttachments[0].clearColor = MTLClearColorMake(clear_color_[0], clear_color_[1], clear_color_[2], clear_color_[3]);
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
            rpd.colorAttachments[0].loadAction = pending_clear_ ? MTLLoadActionClear : MTLLoadActionLoad;
            rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(clear_color_[0], clear_color_[1], clear_color_[2], clear_color_[3]);
        }

        pending_clear_ = false;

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

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        const double target_w = static_cast<double>(std::max(current_fb_width, 1));
        const double target_h = static_cast<double>(std::max(current_fb_height, 1));

        if (viewport_valid_ && viewport_rect_.size.x > 0 && viewport_rect_.size.y > 0) {
            MTLViewport vp;
            vp.originX = static_cast<double>(viewport_rect_.top.x);
            vp.originY = static_cast<double>(viewport_rect_.top.y);
            vp.width = static_cast<double>(viewport_rect_.size.x);
            vp.height = static_cast<double>(viewport_rect_.size.y);
            vp.znear = 0.0;
            vp.zfar = 1.0;
            [enc setViewport:vp];
        } else {
            MTLViewport vp = { 0.0, 0.0, target_w, target_h, 0.0, 1.0 };
            [enc setViewport:vp];
        }

        if (scissor_enabled_ && scissor_rect_.size.x > 0 && scissor_rect_.size.y > 0) {
            const NSUInteger sx = static_cast<NSUInteger>(std::clamp<int>(scissor_rect_.top.x, 0, std::max(current_fb_width - 1, 0)));
            const NSUInteger sy = static_cast<NSUInteger>(std::clamp<int>(scissor_rect_.top.y, 0, std::max(current_fb_height - 1, 0)));
            const NSUInteger sw = static_cast<NSUInteger>(std::min<int>(scissor_rect_.size.x, std::max(current_fb_width - static_cast<int>(sx), 0)));
            const NSUInteger sh = static_cast<NSUInteger>(std::min<int>(scissor_rect_.size.y, std::max(current_fb_height - static_cast<int>(sy), 0)));
            if (sw > 0 && sh > 0) {
                [enc setScissorRect:MTLScissorRect{ sx, sy, sw, sh }];
            }
        }
    }

    void metal_graphics_driver::set_active_framebuffer(metal_framebuffer *fb) {
        if (active_framebuffer_ != fb) {
            end_render_encoder();
            active_framebuffer_ = fb;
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
        std::memcpy(clear_val, cmd.data_, sizeof(clear_val));

        clear_color_[0] = clear_val[0];
        clear_color_[1] = clear_val[1];
        clear_color_[2] = clear_val[2];
        clear_color_[3] = clear_val[3];
        clear_depth_ = clear_val[4];
        clear_stencil_ = static_cast<std::uint32_t>(clear_val[5]);

        end_render_encoder();
        pending_clear_ = true;
        ensure_render_encoder();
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

        id<MTLRenderPipelineState> pso = active_framebuffer_
            ? (id<MTLRenderPipelineState>)brush_pso_rgba_
            : (id<MTLRenderPipelineState>)brush_pso_bgra_;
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
        [enc setRenderPipelineState:pso];
        [enc setVertexBuffer:(id<MTLBuffer>)brush_vbo_ offset:0 atIndex:0];
        [enc setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                        indexCount:6
                         indexType:MTLIndexTypeUInt16
                       indexBuffer:(id<MTLBuffer>)sprite_ibo_
                 indexBufferOffset:0];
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

        id<MTLRenderPipelineState> pso = nil;
        if (mask_draw_texture) {
            pso = active_framebuffer_ ? (id<MTLRenderPipelineState>)mask_pso_rgba_ : (id<MTLRenderPipelineState>)mask_pso_bgra_;
        } else {
            pso = active_framebuffer_ ? (id<MTLRenderPipelineState>)sprite_pso_rgba_ : (id<MTLRenderPipelineState>)sprite_pso_bgra_;
        }

        if (!pso) {
            return;
        }

        auto *mtl_tex = static_cast<metal_texture *>(draw_texture);
        id<MTLTexture> tex0 = (id<MTLTexture>)mtl_tex->native_texture();
        id<MTLSamplerState> samp0 = (id<MTLSamplerState>)mtl_tex->get_or_create_sampler(this);

        id<MTLRenderCommandEncoder> enc = (id<MTLRenderCommandEncoder>)current_render_encoder_;
        [enc setRenderPipelineState:pso];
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

    void metal_graphics_driver::clip_rect(command &cmd) {
        unpack_u64_to_2u32(cmd.data_[0], scissor_rect_.top.x, scissor_rect_.top.y);
        unpack_u64_to_2u32(cmd.data_[1], scissor_rect_.size.x, scissor_rect_.size.y);
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::clip_region(command &cmd) {
        eka2l1::common::region *reg = reinterpret_cast<eka2l1::common::region *>(cmd.data_[0]);
        if (reg && !reg->rects_.empty()) {
            scissor_rect_ = reg->rects_[0];
            apply_viewport_and_scissor();
        }
        delete reg;
    }

    void metal_graphics_driver::set_viewport(const eka2l1::rect &viewport) {
        viewport_rect_ = viewport;
        viewport_valid_ = true;
        apply_viewport_and_scissor();
    }

    void metal_graphics_driver::set_viewport_cmd(command &cmd) {
        eka2l1::rect vp;
        unpack_u64_to_2u32(cmd.data_[0], vp.top.x, vp.top.y);
        unpack_u64_to_2u32(cmd.data_[1], vp.size.x, vp.size.y);
        set_viewport(vp);
    }

    void metal_graphics_driver::set_feature(command &cmd) {
        const graphics_feature feat = static_cast<graphics_feature>(cmd.data_[0]);
        const bool enabled = (cmd.data_[1] != 0);

        switch (feat) {
        case graphics_feature::blend:
            blend_enabled_ = enabled;
            break;
        case graphics_feature::clipping:
            scissor_enabled_ = enabled;
            apply_viewport_and_scissor();
            break;
        default:
            break;
        }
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
        case graphics_driver_bind_framebuffer:
            bind_framebuffer(cmd);
            break;
        case graphics_driver_display:
            display(cmd);
            break;
        case graphics_driver_bind_input_descriptor:
            active_input_descriptors_ = reinterpret_cast<input_descriptors_metal *>(get_graphics_object(cmd.data_[0]));
            break;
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

            for (std::size_t i = 0; i < list->size_; i++) {
                dispatch(list->base_[i]);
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

    bool metal_graphics_driver::support_extension(const graphics_driver_extension /*ext*/) {
        return false;
    }

    bool metal_graphics_driver::query_extension_value(const graphics_driver_extension_query /*query*/, void * /*data_ptr*/) {
        return false;
    }
}
