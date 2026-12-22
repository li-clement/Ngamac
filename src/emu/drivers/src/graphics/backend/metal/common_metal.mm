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

namespace eka2l1::drivers {
    MTLPixelFormat texture_format_to_mtl_pixel_format(const texture_format fmt, const texture_data_type dtype) {
        switch (fmt) {
        case texture_format::r:
        case texture_format::r8:
            return MTLPixelFormatR8Unorm;

        case texture_format::rg:
        case texture_format::rg8:
            return MTLPixelFormatRG8Unorm;

        case texture_format::rgb:
        case texture_format::bgr:
        case texture_format::rgba:
            return MTLPixelFormatRGBA8Unorm;

        case texture_format::bgra:
            return MTLPixelFormatBGRA8Unorm;

        case texture_format::rgba4:
#if TARGET_OS_IPHONE
            return MTLPixelFormatABGR4Unorm;
#else
            return MTLPixelFormatRGBA8Unorm;
#endif

        case texture_format::rgb5_a1:
#if TARGET_OS_IPHONE
            return MTLPixelFormatBGR5A1Unorm;
#else
            return MTLPixelFormatRGBA8Unorm;
#endif

        case texture_format::rgb565:
#if TARGET_OS_IPHONE
            return MTLPixelFormatB5G6R5Unorm;
#else
            return MTLPixelFormatRGBA8Unorm;
#endif

        case texture_format::depth16:
            return MTLPixelFormatDepth16Unorm;

        case texture_format::depth_component:
            return MTLPixelFormatDepth32Float;

        case texture_format::stencil8:
            return MTLPixelFormatStencil8;

        case texture_format::depth_stencil:
        case texture_format::depth24_stencil8:
            return MTLPixelFormatDepth32Float_Stencil8;

        default:
            break;
        }

        if (dtype == texture_data_type::uint_24_8) {
            return MTLPixelFormatDepth32Float_Stencil8;
        }

        return MTLPixelFormatRGBA8Unorm;
    }

    MTLBlendFactor blend_factor_to_mtl(const blend_factor factor) {
        switch (factor) {
        case blend_factor::one:
            return MTLBlendFactorOne;
        case blend_factor::zero:
            return MTLBlendFactorZero;
        case blend_factor::frag_out_alpha:
            return MTLBlendFactorSourceAlpha;
        case blend_factor::one_minus_frag_out_alpha:
            return MTLBlendFactorOneMinusSourceAlpha;
        case blend_factor::current_alpha:
            return MTLBlendFactorDestinationAlpha;
        case blend_factor::one_minus_current_alpha:
            return MTLBlendFactorOneMinusDestinationAlpha;
        case blend_factor::frag_out_color:
            return MTLBlendFactorSourceColor;
        case blend_factor::one_minus_frag_out_color:
            return MTLBlendFactorOneMinusSourceColor;
        case blend_factor::current_color:
            return MTLBlendFactorDestinationColor;
        case blend_factor::one_minus_current_color:
            return MTLBlendFactorOneMinusDestinationColor;
        case blend_factor::frag_out_alpha_saturate:
            return MTLBlendFactorSourceAlphaSaturated;
        case blend_factor::constant_colour:
            return MTLBlendFactorBlendColor;
        case blend_factor::one_minus_constant_colour:
            return MTLBlendFactorOneMinusBlendColor;
        case blend_factor::constant_alpha:
            return MTLBlendFactorBlendAlpha;
        case blend_factor::one_minus_constant_alpha:
            return MTLBlendFactorOneMinusBlendAlpha;
        default:
            return MTLBlendFactorOne;
        }
    }

    MTLBlendOperation blend_equation_to_mtl(const blend_equation eq) {
        switch (eq) {
        case blend_equation::add:
            return MTLBlendOperationAdd;
        case blend_equation::sub:
            return MTLBlendOperationSubtract;
        case blend_equation::isub:
            return MTLBlendOperationReverseSubtract;
        default:
            return MTLBlendOperationAdd;
        }
    }

    MTLCompareFunction condition_func_to_mtl(const condition_func func) {
        switch (func) {
        case condition_func::never:
            return MTLCompareFunctionNever;
        case condition_func::less:
            return MTLCompareFunctionLess;
        case condition_func::less_or_equal:
            return MTLCompareFunctionLessEqual;
        case condition_func::greater:
            return MTLCompareFunctionGreater;
        case condition_func::greater_or_equal:
            return MTLCompareFunctionGreaterEqual;
        case condition_func::equal:
            return MTLCompareFunctionEqual;
        case condition_func::not_equal:
            return MTLCompareFunctionNotEqual;
        case condition_func::always:
            return MTLCompareFunctionAlways;
        default:
            return MTLCompareFunctionAlways;
        }
    }

    MTLStencilOperation stencil_action_to_mtl(const stencil_action action) {
        switch (action) {
        case stencil_action::keep:
            return MTLStencilOperationKeep;
        case stencil_action::replace:
            return MTLStencilOperationReplace;
        case stencil_action::invert:
            return MTLStencilOperationInvert;
        case stencil_action::increment:
            return MTLStencilOperationIncrementClamp;
        case stencil_action::increment_wrap:
            return MTLStencilOperationIncrementWrap;
        case stencil_action::decrement:
            return MTLStencilOperationDecrementClamp;
        case stencil_action::decrement_wrap:
            return MTLStencilOperationDecrementWrap;
        case stencil_action::set_to_zero:
            return MTLStencilOperationZero;
        default:
            return MTLStencilOperationKeep;
        }
    }

    MTLPrimitiveType primitive_mode_to_mtl(const graphics_primitive_mode mode) {
        switch (mode) {
        case graphics_primitive_mode::points:
            return MTLPrimitiveTypePoint;
        case graphics_primitive_mode::lines:
            return MTLPrimitiveTypeLine;
        case graphics_primitive_mode::line_strip:
            return MTLPrimitiveTypeLineStrip;
        case graphics_primitive_mode::triangles:
            return MTLPrimitiveTypeTriangle;
        case graphics_primitive_mode::triangle_strip:
            return MTLPrimitiveTypeTriangleStrip;
        default:
            return MTLPrimitiveTypeTriangle;
        }
    }

    MTLSamplerMinMagFilter filter_option_to_mtl_minmag(const filter_option op) {
        switch (op) {
        case filter_option::nearest:
        case filter_option::nearest_mipmap_nearest:
        case filter_option::nearest_mipmap_linear:
            return MTLSamplerMinMagFilterNearest;
        default:
            return MTLSamplerMinMagFilterLinear;
        }
    }

    MTLSamplerMipFilter filter_option_to_mtl_mip(const filter_option op) {
        switch (op) {
        case filter_option::nearest_mipmap_nearest:
        case filter_option::linear_mipmap_nearest:
            return MTLSamplerMipFilterNearest;
        case filter_option::nearest_mipmap_linear:
        case filter_option::linear_mipmap_linear:
            return MTLSamplerMipFilterLinear;
        default:
            return MTLSamplerMipFilterNotMipmapped;
        }
    }

    MTLSamplerAddressMode addressing_option_to_mtl(const addressing_option op) {
        switch (op) {
        case addressing_option::clamp_to_edge:
            return MTLSamplerAddressModeClampToEdge;
        case addressing_option::repeat:
            return MTLSamplerAddressModeRepeat;
        case addressing_option::mirrored_repeat:
            return MTLSamplerAddressModeMirrorRepeat;
        default:
            return MTLSamplerAddressModeClampToEdge;
        }
    }

    MTLVertexFormat data_format_to_mtl_vertex_format(const int comp_count, const data_format dform, const bool normalized) {
        switch (dform) {
        case data_format::sfloat:
            switch (comp_count) {
            case 1: return MTLVertexFormatFloat;
            case 2: return MTLVertexFormatFloat2;
            case 3: return MTLVertexFormatFloat3;
            case 4: return MTLVertexFormatFloat4;
            default: break;
            }
            break;

        case data_format::byte:
            switch (comp_count) {
            case 1: return normalized ? MTLVertexFormatUCharNormalized : MTLVertexFormatUChar;
            case 2: return normalized ? MTLVertexFormatUChar2Normalized : MTLVertexFormatUChar2;
            case 3: return normalized ? MTLVertexFormatUChar3Normalized : MTLVertexFormatUChar3;
            case 4: return normalized ? MTLVertexFormatUChar4Normalized : MTLVertexFormatUChar4;
            default: break;
            }
            break;

        case data_format::sbyte:
            switch (comp_count) {
            case 1: return normalized ? MTLVertexFormatCharNormalized : MTLVertexFormatChar;
            case 2: return normalized ? MTLVertexFormatChar2Normalized : MTLVertexFormatChar2;
            case 3: return normalized ? MTLVertexFormatChar3Normalized : MTLVertexFormatChar3;
            case 4: return normalized ? MTLVertexFormatChar4Normalized : MTLVertexFormatChar4;
            default: break;
            }
            break;

        case data_format::word:
            switch (comp_count) {
            case 1: return normalized ? MTLVertexFormatUShortNormalized : MTLVertexFormatUShort;
            case 2: return normalized ? MTLVertexFormatUShort2Normalized : MTLVertexFormatUShort2;
            case 3: return normalized ? MTLVertexFormatUShort3Normalized : MTLVertexFormatUShort3;
            case 4: return normalized ? MTLVertexFormatUShort4Normalized : MTLVertexFormatUShort4;
            default: break;
            }
            break;

        case data_format::sword:
            switch (comp_count) {
            case 1: return normalized ? MTLVertexFormatShortNormalized : MTLVertexFormatShort;
            case 2: return normalized ? MTLVertexFormatShort2Normalized : MTLVertexFormatShort2;
            case 3: return normalized ? MTLVertexFormatShort3Normalized : MTLVertexFormatShort3;
            case 4: return normalized ? MTLVertexFormatShort4Normalized : MTLVertexFormatShort4;
            default: break;
            }
            break;

        case data_format::uint:
            switch (comp_count) {
            case 1: return MTLVertexFormatUInt;
            case 2: return MTLVertexFormatUInt2;
            case 3: return MTLVertexFormatUInt3;
            case 4: return MTLVertexFormatUInt4;
            default: break;
            }
            break;

        case data_format::sint:
        case data_format::fixed:
            switch (comp_count) {
            case 1: return MTLVertexFormatInt;
            case 2: return MTLVertexFormatInt2;
            case 3: return MTLVertexFormatInt3;
            case 4: return MTLVertexFormatInt4;
            default: break;
            }
            break;

        default:
            break;
        }

        return MTLVertexFormatFloat4;
    }

    MTLTextureSwizzle channel_swizzle_to_mtl(const channel_swizzle swizzle) {
        switch (swizzle) {
        case channel_swizzle::red:
            return MTLTextureSwizzleRed;
        case channel_swizzle::green:
            return MTLTextureSwizzleGreen;
        case channel_swizzle::blue:
            return MTLTextureSwizzleBlue;
        case channel_swizzle::alpha:
            return MTLTextureSwizzleAlpha;
        case channel_swizzle::zero:
            return MTLTextureSwizzleZero;
        case channel_swizzle::one:
            return MTLTextureSwizzleOne;
        default:
            return MTLTextureSwizzleRed;
        }
    }
}
