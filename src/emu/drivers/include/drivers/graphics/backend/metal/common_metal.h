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

#include <drivers/graphics/common.h>

#ifdef __OBJC__
#import <Metal/Metal.h>
#endif

namespace eka2l1::drivers {
#ifdef __OBJC__
    // 将内部纹理格式转换为 Metal 像素格式
    MTLPixelFormat texture_format_to_mtl_pixel_format(const texture_format fmt, const texture_data_type dtype);

    // 将混合因子转换为 Metal 混合因子
    MTLBlendFactor blend_factor_to_mtl(const blend_factor factor);

    // 将混合方程转换为 Metal 混合操作
    MTLBlendOperation blend_equation_to_mtl(const blend_equation eq);

    // 将比较函数转换为 Metal 深度/模板比较函数
    MTLCompareFunction condition_func_to_mtl(const condition_func func);

    // 将模板操作转换为 Metal 模板操作
    MTLStencilOperation stencil_action_to_mtl(const stencil_action action);

    // 将图元类型转换为 Metal 图元类型
    MTLPrimitiveType primitive_mode_to_mtl(const graphics_primitive_mode mode);

    // 将采样过滤模式转换为 Metal 过滤模式
    MTLSamplerMinMagFilter filter_option_to_mtl_minmag(const filter_option op);
    MTLSamplerMipFilter filter_option_to_mtl_mip(const filter_option op);

    // 将寻址模式转换为 Metal 采样寻址模式
    MTLSamplerAddressMode addressing_option_to_mtl(const addressing_option op);

    // 将顶点属性格式转换为 Metal 顶点格式
    MTLVertexFormat data_format_to_mtl_vertex_format(const int comp_count, const data_format dform, const bool normalized);

    // 将通道 swizzle 转换为 Metal 纹理 swizzle
    MTLTextureSwizzle channel_swizzle_to_mtl(const channel_swizzle swizzle);
#endif
}
