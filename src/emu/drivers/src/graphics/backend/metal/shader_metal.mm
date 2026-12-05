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

#include <common/log.h>
#include <drivers/graphics/backend/metal/graphics_metal.h>
#include <drivers/graphics/backend/metal/shader_metal.h>

#import <Metal/Metal.h>

namespace eka2l1::drivers {
    metal_shader_module::~metal_shader_module() {
        release_objects();
    }

    void metal_shader_module::release_objects() {
        if (mtl_function_) {
            [(id<MTLFunction>)mtl_function_ release];
            mtl_function_ = nullptr;
        }
        if (mtl_library_) {
            [(id<MTLLibrary>)mtl_library_ release];
            mtl_library_ = nullptr;
        }
    }

    bool metal_shader_module::create(graphics_driver *driver, const char *data, const std::size_t size,
        const shader_module_type type, std::string *compile_log) {
        if (!data || size == 0) {
            return false;
        }

        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
        if (!device) {
            return false;
        }

        release_objects();
        type_ = type;

        NSString *source = [[NSString alloc] initWithBytes:data length:size encoding:NSUTF8StringEncoding];
        if (!source) {
            return false;
        }

        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
        [source release];

        if (!library) {
            if (error) {
                const char *err_str = [[error localizedDescription] UTF8String];
                if (compile_log && err_str) {
                    *compile_log = err_str;
                }
                LOG_ERROR(DRIVER_GRAPHICS, "Metal shader compile failed: {}", err_str ? err_str : "unknown error");
            }
            return false;
        }

        NSString *entry_name = (type == shader_module_type::vertex) ? @"vertex_main" : @"fragment_main";
        id<MTLFunction> func = [library newFunctionWithName:entry_name];
        if (!func && [[library functionNames] count] > 0) {
            func = [library newFunctionWithName:[library functionNames][0]];
        }

        if (!func) {
            [library release];
            if (compile_log) {
                *compile_log = "No matching entry function found in Metal shader library";
            }
            return false;
        }

        mtl_library_ = (void *)library;
        mtl_function_ = (void *)func;
        return true;
    }

    metal_shader_program::~metal_shader_program() {
        release_functions();
    }

    void metal_shader_program::release_functions() {
        if (vertex_function_) {
            [(id<MTLFunction>)vertex_function_ release];
            vertex_function_ = nullptr;
        }
        if (fragment_function_) {
            [(id<MTLFunction>)fragment_function_ release];
            fragment_function_ = nullptr;
        }
    }

    bool metal_shader_program::create(graphics_driver * /*driver*/, shader_module *vertex_module,
        shader_module *fragment_module, std::string * /*link_log*/) {
        auto *vert = static_cast<metal_shader_module *>(vertex_module);
        auto *frag = static_cast<metal_shader_module *>(fragment_module);
        if (!vert || !frag || !vert->native_function() || !frag->native_function()) {
            return false;
        }

        release_functions();

        id<MTLFunction> vf = (id<MTLFunction>)vert->native_function();
        id<MTLFunction> ff = (id<MTLFunction>)frag->native_function();
        [vf retain];
        [ff retain];

        vertex_function_ = (void *)vf;
        fragment_function_ = (void *)ff;
        return true;
    }

    bool metal_shader_program::use(graphics_driver *driver) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        mtl_drv->set_active_program(this);
        return true;
    }

    std::optional<int> metal_shader_program::get_uniform_location(const std::string & /*name*/) {
        return std::nullopt;
    }

    std::optional<int> metal_shader_program::get_attrib_location(const std::string & /*name*/) {
        return std::nullopt;
    }
}
