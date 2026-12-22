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

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstring>
#include <mutex>
#include <sstream>

#ifdef EKA2L1_METAL_HAS_SPIRV_CROSS
#include <glslang/Public/ResourceLimits.h>
#include <glslang/Public/ShaderLang.h>
#include <glslang/SPIRV/GlslangToSpv.h>
#include <spirv_cross/spirv_msl.hpp>
#endif

namespace eka2l1::drivers {
#ifdef EKA2L1_METAL_HAS_SPIRV_CROSS
    static std::once_flag g_glslang_init_flag;

    static void ensure_glslang_initialized() {
        std::call_once(g_glslang_init_flag, []() {
            glslang::InitializeProcess();
        });
    }

    static bool is_ident_char(char c) {
        return std::isalnum(static_cast<unsigned char>(c)) || c == '_';
    }

    static std::string replace_word(const std::string &src, const std::string &word, const std::string &replacement) {
        std::string out;
        out.reserve(src.size() + 32);
        std::size_t i = 0;
        const std::size_t n = src.size();
        const std::size_t wlen = word.size();

        while (i < n) {
            if (i + 1 < n && src[i] == '/' && src[i + 1] == '/') {
                std::size_t end = src.find('\n', i);
                if (end == std::string::npos) end = n;
                out.append(src, i, end - i);
                i = end;
                continue;
            }
            if (i + 1 < n && src[i] == '/' && src[i + 1] == '*') {
                std::size_t end = src.find("*/", i + 2);
                end = (end == std::string::npos) ? n : (end + 2);
                out.append(src, i, end - i);
                i = end;
                continue;
            }
            if (i + wlen <= n && src.compare(i, wlen, word) == 0) {
                const bool left_ok = (i == 0) || !is_ident_char(src[i - 1]);
                const bool right_ok = (i + wlen == n) || !is_ident_char(src[i + wlen]);
                if (left_ok && right_ok) {
                    out.append(replacement);
                    i += wlen;
                    continue;
                }
            }
            out.push_back(src[i++]);
        }
        return out;
    }

    static bool contains_word(const std::string &src, const std::string &word) {
        const std::size_t n = src.size();
        const std::size_t wlen = word.size();
        std::size_t pos = 0;
        while ((pos = src.find(word, pos)) != std::string::npos) {
            const bool left_ok = (pos == 0) || !is_ident_char(src[pos - 1]);
            const bool right_ok = (pos + wlen == n) || !is_ident_char(src[pos + wlen]);
            if (left_ok && right_ok) {
                return true;
            }
            pos += wlen;
        }
        return false;
    }

    static std::string trim_ws(const std::string &s) {
        std::size_t b = 0;
        while (b < s.size() && std::isspace(static_cast<unsigned char>(s[b]))) ++b;
        std::size_t e = s.size();
        while (e > b && std::isspace(static_cast<unsigned char>(s[e - 1]))) --e;
        return s.substr(b, e - b);
    }

    static bool is_opaque_glsl_type(const std::string &type_tok) {
        return type_tok.find("sampler") != std::string::npos ||
               type_tok.find("image") != std::string::npos ||
               type_tok.find("atomic_uint") != std::string::npos ||
               type_tok.find("subpassInput") != std::string::npos;
    }

    // 将顶层松散 uniform 打包为单一 std140 UBO（binding=24），同时规范化 GLSL 100/120/140/300es -> 450 core
    static std::string preprocess_glsl_for_metal(const std::string &raw, const shader_module_type type) {
        // 1. 剥离原始 #version 行，保留其余内容
        std::istringstream iss(raw);
        std::string line;
        std::string body;
        body.reserve(raw.size() + 256);

        while (std::getline(iss, line)) {
            std::string trimmed = trim_ws(line);
            if (trimmed.rfind("#version", 0) == 0) {
                continue;
            }
            body.append(line);
            body.push_back('\n');
        }

        // 2. 处理旧版 GLSL 100 / 120 语法
        std::string header = "#version 450 core\n";
        if (type == shader_module_type::vertex) {
            if (contains_word(body, "attribute")) {
                body = replace_word(body, "attribute", "in");
            }
            if (contains_word(body, "varying")) {
                body = replace_word(body, "varying", "out");
            }
        } else {
            if (contains_word(body, "varying")) {
                body = replace_word(body, "varying", "in");
            }
            if (contains_word(body, "gl_FragColor")) {
                header += "layout(location = 0) out vec4 eka_gl_FragColor;\n";
                header += "#define gl_FragColor eka_gl_FragColor\n";
            }
        }

        if (contains_word(body, "texture2D")) {
            header += "#define texture2D texture\n";
        }
        if (contains_word(body, "textureCube")) {
            header += "#define textureCube texture\n";
        }
        if (contains_word(body, "texture2DProj")) {
            header += "#define texture2DProj textureProj\n";
        }
        if (contains_word(body, "texture2DLod")) {
            header += "#define texture2DLod textureLod\n";
        }
        if (contains_word(body, "textureCubeLod")) {
            header += "#define textureCubeLod textureLod\n";
        }

        // 3. 扫描顶层语句（大括号深度 0），提取非 opaque uniform 声明合并到单一 UBO
        std::string out;
        out.reserve(body.size() + 512);

        std::vector<std::string> ubo_members;
        std::size_t ubo_insert_pos = std::string::npos;
        int next_sampler_binding = 0;

        int brace_depth = 0;
        std::size_t i = 0;
        const std::size_t n = body.size();

        while (i < n) {
            // 跳过空白
            if (std::isspace(static_cast<unsigned char>(body[i]))) {
                out.push_back(body[i++]);
                continue;
            }
            // 单行注释
            if (i + 1 < n && body[i] == '/' && body[i + 1] == '/') {
                std::size_t end = body.find('\n', i);
                if (end == std::string::npos) end = n;
                out.append(body, i, end - i);
                i = end;
                continue;
            }
            // 多行注释
            if (i + 1 < n && body[i] == '/' && body[i + 1] == '*') {
                std::size_t end = body.find("*/", i + 2);
                end = (end == std::string::npos) ? n : (end + 2);
                out.append(body, i, end - i);
                i = end;
                continue;
            }
            // 预处理指令
            if (body[i] == '#') {
                std::size_t end = body.find('\n', i);
                if (end == std::string::npos) end = n;
                out.append(body, i, end - i);
                i = end;
                continue;
            }

            // 仅在顶层（brace_depth == 0）识别 uniform 声明
            if (brace_depth == 0) {
                std::size_t stmt_start = i;
                // 检查是否以 "uniform" 或 "layout(...) uniform" 开头
                std::size_t p = i;
                bool has_layout = false;
                if (body.compare(p, 6, "layout") == 0 && (p + 6 < n && !is_ident_char(body[p + 6]))) {
                    std::size_t lp = body.find('(', p + 6);
                    if (lp != std::string::npos) {
                        int paren = 1;
                        std::size_t rp = lp + 1;
                        while (rp < n && paren > 0) {
                            if (body[rp] == '(') ++paren;
                            else if (body[rp] == ')') --paren;
                            ++rp;
                        }
                        if (paren == 0) {
                            p = rp;
                            while (p < n && std::isspace(static_cast<unsigned char>(body[p]))) ++p;
                            has_layout = true;
                        }
                    }
                }

                if (p + 7 <= n && body.compare(p, 7, "uniform") == 0 && (p + 7 == n || !is_ident_char(body[p + 7]))) {
                    // 找到语句结尾 ';' 或块起始 '{'
                    std::size_t scan = p + 7;
                    bool is_block = false;
                    while (scan < n && body[scan] != ';') {
                        if (body[scan] == '{') {
                            is_block = true;
                            break;
                        }
                        ++scan;
                    }

                    if (!is_block && scan < n && body[scan] == ';') {
                        std::string decl_after_uniform = trim_ws(body.substr(p + 7, scan - (p + 7)));

                        // 提取类型 token（跳过精度限定符 lowp/mediump/highp）
                        std::istringstream tok_ss(decl_after_uniform);
                        std::string tok;
                        std::string type_tok;
                        while (tok_ss >> tok) {
                            if (tok == "lowp" || tok == "mediump" || tok == "highp" || tok == "flat" || tok == "smooth") {
                                continue;
                            }
                            type_tok = tok;
                            break;
                        }

                        if (is_opaque_glsl_type(type_tok)) {
                            // 采样器保留在顶层，并分配显式 binding
                            if (!has_layout) {
                                out += "layout(binding = " + std::to_string(next_sampler_binding++) + ") ";
                                out.append(body, p, (scan + 1) - p);
                            } else {
                                out.append(body, stmt_start, (scan + 1) - stmt_start);
                            }
                        } else {
                            // 去除 GLSL 450 UBO 不允许的默认值初始化器（= ...）
                            std::size_t eq_pos = decl_after_uniform.find('=');
                            if (eq_pos != std::string::npos) {
                                decl_after_uniform = trim_ws(decl_after_uniform.substr(0, eq_pos));
                            }
                            if (!decl_after_uniform.empty()) {
                                ubo_members.push_back(decl_after_uniform + ";");
                                ubo_insert_pos = out.size();
                            }
                        }

                        i = scan + 1;
                        continue;
                    }
                }
            }

            if (body[i] == '{') {
                ++brace_depth;
            } else if (body[i] == '}') {
                if (brace_depth > 0) --brace_depth;
            }

            out.push_back(body[i++]);
        }

        if (!ubo_members.empty()) {
            const std::uint32_t glsl_ubo_binding = (type == shader_module_type::vertex)
                ? METAL_UNIFORM_BUFFER_SLOT
                : (METAL_UNIFORM_BUFFER_SLOT + 1);
            const char *ubo_name = (type == shader_module_type::vertex) ? "EkaVertUniforms" : "EkaFragUniforms";
            std::string ubo_decl = "\nlayout(std140, binding = " + std::to_string(glsl_ubo_binding) + ") uniform " + ubo_name + " {\n";
            for (const auto &m : ubo_members) {
                ubo_decl += "    " + m + "\n";
            }
            ubo_decl += "};\n";

            if (ubo_insert_pos != std::string::npos && ubo_insert_pos <= out.size()) {
                out.insert(ubo_insert_pos, ubo_decl);
            } else {
                out = ubo_decl + out;
            }
        }

        return header + out;
    }

    static shader_var_type spirv_type_to_shader_var_type(const spirv_cross::SPIRType &t) {
        if (t.basetype == spirv_cross::SPIRType::SampledImage || t.basetype == spirv_cross::SPIRType::Image) {
            switch (t.image.dim) {
            case spv::Dim1D:
                return shader_var_type::sampler1d;
            case spv::DimCube:
                return shader_var_type::sampler_cube;
            default:
                return shader_var_type::sampler2d;
            }
        }

        if (t.columns > 1) {
            if (t.columns == 2 && t.vecsize == 2) return shader_var_type::mat2;
            if (t.columns == 3 && t.vecsize == 3) return shader_var_type::mat3;
            if (t.columns == 4 && t.vecsize == 4) return shader_var_type::mat4;
            return shader_var_type::mat4;
        }

        if (t.basetype == spirv_cross::SPIRType::Boolean) {
            switch (t.vecsize) {
            case 2: return shader_var_type::bvec2;
            case 3: return shader_var_type::bvec3;
            case 4: return shader_var_type::bvec4;
            default: return shader_var_type::boolean;
            }
        }

        if (t.basetype == spirv_cross::SPIRType::Int || t.basetype == spirv_cross::SPIRType::UInt) {
            switch (t.vecsize) {
            case 2: return shader_var_type::ivec2;
            case 3: return shader_var_type::ivec3;
            case 4: return shader_var_type::ivec4;
            default: return shader_var_type::integer;
            }
        }

        switch (t.vecsize) {
        case 2: return shader_var_type::vec2;
        case 3: return shader_var_type::vec3;
        case 4: return shader_var_type::vec4;
        default: return shader_var_type::real;
        }
    }

    static void reflect_ubo_struct_recursive(
        const spirv_cross::CompilerMSL &comp,
        const spirv_cross::SPIRType &struct_type,
        const std::string &prefix,
        const std::uint32_t base_offset,
        const bool is_vertex,
        std::vector<metal_uniform_info> &uniforms,
        std::unordered_map<std::string, std::int32_t> &uniform_name_map) {
        for (std::uint32_t m = 0; m < static_cast<std::uint32_t>(struct_type.member_types.size()); ++m) {
            const std::string member_name = comp.get_member_name(struct_type.self, m);
            const std::uint32_t member_off = base_offset + comp.type_struct_member_offset(struct_type, m);
            const spirv_cross::SPIRType &mtype = comp.get_type(struct_type.member_types[m]);

            const std::string full_name = prefix.empty() ? member_name : (prefix + "." + member_name);
            const std::uint32_t arr_count = (!mtype.array.empty() && mtype.array[0] > 0) ? mtype.array[0] : 1;
            const std::uint32_t arr_stride = (!mtype.array.empty()) ? comp.type_struct_member_array_stride(struct_type, m) : 0;

            if (mtype.basetype == spirv_cross::SPIRType::Struct) {
                if (!mtype.array.empty()) {
                    for (std::uint32_t elem = 0; elem < arr_count; ++elem) {
                        reflect_ubo_struct_recursive(
                            comp, mtype,
                            full_name + "[" + std::to_string(elem) + "]",
                            member_off + elem * arr_stride,
                            is_vertex, uniforms, uniform_name_map);
                    }
                } else {
                    reflect_ubo_struct_recursive(comp, mtype, full_name, member_off, is_vertex, uniforms, uniform_name_map);
                }
                continue;
            }

            const std::uint32_t mat_stride = (mtype.columns > 1) ? comp.type_struct_member_matrix_stride(struct_type, m) : 0;
            const shader_var_type vtype = spirv_type_to_shader_var_type(mtype);

            auto it = uniform_name_map.find(full_name);
            std::int32_t loc = -1;
            if (it == uniform_name_map.end()) {
                loc = static_cast<std::int32_t>(uniforms.size());
                metal_uniform_info info{};
                info.name = full_name;
                info.location = loc;
                info.var_type = vtype;
                info.array_size = static_cast<std::int32_t>(arr_count);
                uniforms.push_back(info);
                uniform_name_map.emplace(full_name, loc);
            } else {
                loc = it->second;
            }

            auto &entry = uniforms[static_cast<std::size_t>(loc)];
            if (is_vertex) {
                entry.vert_offset = static_cast<std::int32_t>(member_off);
                entry.vert_array_stride = arr_stride;
                entry.vert_matrix_stride = mat_stride;
            } else {
                entry.frag_offset = static_cast<std::int32_t>(member_off);
                entry.frag_array_stride = arr_stride;
                entry.frag_matrix_stride = mat_stride;
            }
        }
    }

    static void write_uniform_to_ub(
        std::vector<std::uint8_t> &ub,
        const std::int32_t offset,
        const std::uint32_t array_stride,
        const std::uint32_t matrix_stride,
        const shader_var_type var_type,
        const std::int32_t max_array_size,
        const std::uint8_t *data,
        const std::size_t byte_size) {
        if (offset < 0 || !data || byte_size == 0 || static_cast<std::size_t>(offset) >= ub.size()) {
            return;
        }

        auto safe_copy = [&](std::size_t dst_off, const std::uint8_t *src, std::size_t len) {
            if (dst_off >= ub.size()) return;
            const std::size_t clamped = std::min(len, ub.size() - dst_off);
            std::memcpy(ub.data() + dst_off, src, clamped);
        };

        std::size_t elem_src_bytes = 4;
        std::uint32_t cols = 1;
        std::size_t col_src_bytes = 4;

        switch (var_type) {
        case shader_var_type::integer:
        case shader_var_type::real:
        case shader_var_type::boolean:
            elem_src_bytes = 4;
            cols = 1;
            col_src_bytes = 4;
            break;
        case shader_var_type::vec2:
        case shader_var_type::ivec2:
        case shader_var_type::bvec2:
            elem_src_bytes = 8;
            cols = 1;
            col_src_bytes = 8;
            break;
        case shader_var_type::vec3:
        case shader_var_type::ivec3:
        case shader_var_type::bvec3:
            elem_src_bytes = 12;
            cols = 1;
            col_src_bytes = 12;
            break;
        case shader_var_type::vec4:
        case shader_var_type::ivec4:
        case shader_var_type::bvec4:
            elem_src_bytes = 16;
            cols = 1;
            col_src_bytes = 16;
            break;
        case shader_var_type::mat2:
            elem_src_bytes = 16;
            cols = 2;
            col_src_bytes = 8;
            break;
        case shader_var_type::mat3:
            elem_src_bytes = 36;
            cols = 3;
            col_src_bytes = 12;
            break;
        case shader_var_type::mat4:
            elem_src_bytes = 64;
            cols = 4;
            col_src_bytes = 16;
            break;
        default:
            safe_copy(static_cast<std::size_t>(offset), data, byte_size);
            return;
        }

        const std::size_t elem_count = std::min<std::size_t>(
            std::max<std::size_t>(1, byte_size / elem_src_bytes),
            static_cast<std::size_t>(std::max<std::int32_t>(max_array_size, 1)));

        const std::uint32_t eff_mat_stride = (matrix_stride > 0) ? matrix_stride : static_cast<std::uint32_t>(col_src_bytes == 12 ? 16 : col_src_bytes);
        const std::uint32_t eff_arr_stride = (array_stride > 0) ? array_stride : static_cast<std::uint32_t>(cols * eff_mat_stride);

        for (std::size_t e = 0; e < elem_count; ++e) {
            const std::size_t dst_elem_base = static_cast<std::size_t>(offset) + e * eff_arr_stride;
            const std::uint8_t *src_elem = data + e * elem_src_bytes;

            if (cols == 1) {
                safe_copy(dst_elem_base, src_elem, col_src_bytes);
            } else {
                for (std::uint32_t c = 0; c < cols; ++c) {
                    safe_copy(dst_elem_base + c * eff_mat_stride, src_elem + c * col_src_bytes, col_src_bytes);
                }
            }
        }
    }
#endif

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

        release_objects();
        type_ = type;
        raw_source_.assign(data, size);

        // 支持直接传入原生 MSL 着色器
        if (raw_source_.find("#include <metal_stdlib>") != std::string::npos) {
            is_native_msl_ = true;
            auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
            id<MTLDevice> device = (id<MTLDevice>)mtl_drv->native_device();
            if (!device) {
                return false;
            }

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
                    LOG_ERROR(DRIVER_GRAPHICS, "Metal native shader compile failed: {}", err_str ? err_str : "unknown error");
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

        is_native_msl_ = false;

#ifdef EKA2L1_METAL_HAS_SPIRV_CROSS
        ensure_glslang_initialized();
        preprocessed_glsl_ = preprocess_glsl_for_metal(raw_source_, type);

        const EShLanguage stage = (type == shader_module_type::vertex) ? EShLangVertex : EShLangFragment;
        glslang::TShader shader(stage);
        const char *src_ptr = preprocessed_glsl_.c_str();
        const int src_len = static_cast<int>(preprocessed_glsl_.size());
        shader.setStringsWithLengths(&src_ptr, &src_len, 1);
        shader.setEnvInput(glslang::EShSourceGlsl, stage, glslang::EShClientOpenGL, 450);
        shader.setEnvClient(glslang::EShClientOpenGL, glslang::EShTargetOpenGL_450);
        shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
        shader.setAutoMapLocations(true);
        shader.setAutoMapBindings(true);

        const EShMessages messages = static_cast<EShMessages>(EShMsgSpvRules | EShMsgDefault);
        if (!shader.parse(GetDefaultResources(), 450, ECoreProfile, false, false, messages)) {
            const char *info_log = shader.getInfoLog();
            if (compile_log && info_log) {
                *compile_log = info_log;
            }
            LOG_ERROR(DRIVER_GRAPHICS, "Metal GLSL parse failed ({}): {}",
                type == shader_module_type::vertex ? "vert" : "frag",
                info_log ? info_log : "unknown error");
            return false;
        }

        return true;
#else
        if (compile_log) {
            *compile_log = "Metal backend built without glslang/SPIRV-Cross support";
        }
        LOG_ERROR(DRIVER_GRAPHICS, "Metal backend built without glslang/SPIRV-Cross; cannot compile GLSL shader");
        return false;
#endif
    }

    static std::atomic<std::uint64_t> g_next_metal_program_id{ 1 };

    metal_shader_program::metal_shader_program()
        : program_id_(g_next_metal_program_id.fetch_add(1, std::memory_order_relaxed)) {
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
        if (vertex_library_) {
            [(id<MTLLibrary>)vertex_library_ release];
            vertex_library_ = nullptr;
        }
        if (fragment_library_) {
            [(id<MTLLibrary>)fragment_library_ release];
            fragment_library_ = nullptr;
        }
    }

    void metal_shader_program::build_metadata_blob() {
        metadata_blob_.clear();
        metadata_blob_.resize(16, 0);

        const std::uint16_t total_attributes = static_cast<std::uint16_t>(attributes_.size());
        const std::uint16_t total_uniforms = static_cast<std::uint16_t>(uniforms_.size());

        std::uint16_t max_attr_len = 0;
        for (const auto &a : attributes_) {
            max_attr_len = std::max<std::uint16_t>(max_attr_len, static_cast<std::uint16_t>(a.name.size() + 1));
        }

        std::uint16_t max_unif_len = 0;
        for (const auto &u : uniforms_) {
            max_unif_len = std::max<std::uint16_t>(max_unif_len, static_cast<std::uint16_t>(u.name.size() + 1));
        }

        reinterpret_cast<std::uint16_t *>(metadata_blob_.data())[0] = 16;

        std::vector<std::uint16_t> offsets;
        offsets.reserve(total_attributes);

        for (const auto &a : attributes_) {
            offsets.push_back(static_cast<std::uint16_t>(metadata_blob_.size()));
            const std::uint8_t nlen = static_cast<std::uint8_t>(std::min<std::size_t>(a.name.size(), 255));
            metadata_blob_.push_back(nlen);
            metadata_blob_.insert(metadata_blob_.end(), a.name.data(), a.name.data() + nlen);

            const std::int32_t loc = a.location;
            const shader_var_type vt = a.var_type;
            const std::int32_t sz = a.array_size;
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&loc), reinterpret_cast<const std::uint8_t *>(&loc) + sizeof(loc));
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&vt), reinterpret_cast<const std::uint8_t *>(&vt) + sizeof(vt));
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&sz), reinterpret_cast<const std::uint8_t *>(&sz) + sizeof(sz));
        }

        for (const auto off : offsets) {
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&off), reinterpret_cast<const std::uint8_t *>(&off) + sizeof(off));
        }

        const std::uint16_t uniform_start = static_cast<std::uint16_t>(metadata_blob_.size());
        offsets.clear();
        offsets.reserve(total_uniforms);

        for (const auto &u : uniforms_) {
            offsets.push_back(static_cast<std::uint16_t>(metadata_blob_.size()));
            std::size_t insert_len = u.name.size();
            if (insert_len > 3 && u.name[insert_len - 3] == '[' && u.name[insert_len - 2] == '0' && u.name[insert_len - 1] == ']') {
                insert_len -= 3;
            }
            const std::uint8_t nlen = static_cast<std::uint8_t>(std::min<std::size_t>(insert_len, 255));
            metadata_blob_.push_back(nlen);
            metadata_blob_.insert(metadata_blob_.end(), u.name.data(), u.name.data() + nlen);

            const std::int32_t loc = u.location;
            const shader_var_type vt = u.var_type;
            const std::int32_t sz = u.array_size;
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&loc), reinterpret_cast<const std::uint8_t *>(&loc) + sizeof(loc));
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&vt), reinterpret_cast<const std::uint8_t *>(&vt) + sizeof(vt));
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&sz), reinterpret_cast<const std::uint8_t *>(&sz) + sizeof(sz));
        }

        for (const auto off : offsets) {
            metadata_blob_.insert(metadata_blob_.end(), reinterpret_cast<const std::uint8_t *>(&off), reinterpret_cast<const std::uint8_t *>(&off) + sizeof(off));
        }

        auto *hdr = reinterpret_cast<std::uint16_t *>(metadata_blob_.data());
        hdr[0] = 16;
        hdr[1] = uniform_start;
        hdr[2] = total_attributes;
        hdr[3] = total_uniforms;
        hdr[4] = max_attr_len;
        hdr[5] = max_unif_len;
        hdr[6] = static_cast<std::uint16_t>(metadata_blob_.size());
        hdr[7] = 0;
    }

    bool metal_shader_program::create(graphics_driver *driver, shader_module *vertex_module,
        shader_module *fragment_module, std::string *link_log) {
        auto *vert = static_cast<metal_shader_module *>(vertex_module);
        auto *frag = static_cast<metal_shader_module *>(fragment_module);
        if (!vert || !frag) {
            return false;
        }

        release_functions();
        attributes_.clear();
        uniforms_.clear();
        attrib_name_map_.clear();
        uniform_name_map_.clear();
        vert_ub_data_.clear();
        frag_ub_data_.clear();
        metadata_blob_.clear();

        // 原生 MSL 模块快速路径
        if (vert->is_native_msl() && frag->is_native_msl()) {
            if (!vert->native_function() || !frag->native_function()) {
                return false;
            }
            id<MTLFunction> vf = (id<MTLFunction>)vert->native_function();
            id<MTLFunction> ff = (id<MTLFunction>)frag->native_function();
            [vf retain];
            [ff retain];
            vertex_function_ = (void *)vf;
            fragment_function_ = (void *)ff;
            build_metadata_blob();
            return true;
        }

#ifdef EKA2L1_METAL_HAS_SPIRV_CROSS
        ensure_glslang_initialized();

        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        id<MTLDevice> device = mtl_drv ? (id<MTLDevice>)mtl_drv->native_device() : nil;
        if (!device) {
            return false;
        }

        glslang::TShader vshader(EShLangVertex);
        const char *vsrc = vert->preprocessed_glsl().c_str();
        const int vlen = static_cast<int>(vert->preprocessed_glsl().size());
        vshader.setStringsWithLengths(&vsrc, &vlen, 1);
        vshader.setEnvInput(glslang::EShSourceGlsl, EShLangVertex, glslang::EShClientOpenGL, 450);
        vshader.setEnvClient(glslang::EShClientOpenGL, glslang::EShTargetOpenGL_450);
        vshader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
        vshader.setAutoMapLocations(true);
        vshader.setAutoMapBindings(true);

        glslang::TShader fshader(EShLangFragment);
        const char *fsrc = frag->preprocessed_glsl().c_str();
        const int flen = static_cast<int>(frag->preprocessed_glsl().size());
        fshader.setStringsWithLengths(&fsrc, &flen, 1);
        fshader.setEnvInput(glslang::EShSourceGlsl, EShLangFragment, glslang::EShClientOpenGL, 450);
        fshader.setEnvClient(glslang::EShClientOpenGL, glslang::EShTargetOpenGL_450);
        fshader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
        fshader.setAutoMapLocations(true);
        fshader.setAutoMapBindings(true);

        const EShMessages messages = static_cast<EShMessages>(EShMsgSpvRules | EShMsgDefault);
        if (!vshader.parse(GetDefaultResources(), 450, ECoreProfile, false, false, messages)) {
            if (link_log) *link_log = vshader.getInfoLog();
            LOG_ERROR(DRIVER_GRAPHICS, "Metal program vert parse failed: {}", vshader.getInfoLog());
            return false;
        }
        if (!fshader.parse(GetDefaultResources(), 450, ECoreProfile, false, false, messages)) {
            if (link_log) *link_log = fshader.getInfoLog();
            LOG_ERROR(DRIVER_GRAPHICS, "Metal program frag parse failed: {}", fshader.getInfoLog());
            return false;
        }

        glslang::TProgram program;
        program.addShader(&vshader);
        program.addShader(&fshader);
        if (!program.link(messages)) {
            if (link_log) *link_log = program.getInfoLog();
            LOG_ERROR(DRIVER_GRAPHICS, "Metal program link failed: {}", program.getInfoLog());
            return false;
        }
        program.mapIO();

        std::vector<std::uint32_t> vert_spv;
        std::vector<std::uint32_t> frag_spv;
        glslang::SpvOptions spv_opts{};
        spv_opts.disableOptimizer = false;
        spv_opts.optimizeSize = false;
        glslang::GlslangToSpv(*program.getIntermediate(EShLangVertex), vert_spv, &spv_opts);
        glslang::GlslangToSpv(*program.getIntermediate(EShLangFragment), frag_spv, &spv_opts);

        if (vert_spv.empty() || frag_spv.empty()) {
            if (link_log) *link_log = "Failed to generate SPIR-V from GLSL";
            return false;
        }

        std::string vert_msl;
        std::string frag_msl;

        try {
            auto configure_msl_compiler = [](spirv_cross::CompilerMSL &comp, spv::ExecutionModel model) {
                spirv_cross::CompilerMSL::Options msl_opts;
#if TARGET_OS_IPHONE
                msl_opts.platform = spirv_cross::CompilerMSL::Options::iOS;
                msl_opts.set_msl_version(2, 0);
#else
                msl_opts.platform = spirv_cross::CompilerMSL::Options::macOS;
                msl_opts.set_msl_version(2, 1);
#endif
                msl_opts.enable_point_size_builtin = true;
                comp.set_msl_options(msl_opts);

                spirv_cross::CompilerGLSL::Options common_opts = comp.get_common_options();
                common_opts.vertex.fixup_clipspace = true;
                common_opts.vertex.flip_vert_y = true;
                comp.set_common_options(common_opts);

                spirv_cross::MSLResourceBinding ubo_bind{};
                ubo_bind.stage = model;
                ubo_bind.desc_set = 0;
                ubo_bind.binding = (model == spv::ExecutionModelVertex)
                    ? METAL_UNIFORM_BUFFER_SLOT
                    : (METAL_UNIFORM_BUFFER_SLOT + 1);
                ubo_bind.msl_buffer = METAL_UNIFORM_BUFFER_SLOT;
                comp.add_msl_resource_binding(ubo_bind);
            };

            spirv_cross::CompilerMSL vcomp(std::move(vert_spv));
            configure_msl_compiler(vcomp, spv::ExecutionModelVertex);

            spirv_cross::CompilerMSL fcomp(std::move(frag_spv));
            configure_msl_compiler(fcomp, spv::ExecutionModelFragment);

            // 反射顶点输入属性
            const auto vres = vcomp.get_shader_resources();
            for (const auto &in : vres.stage_inputs) {
                const auto &itype = vcomp.get_type(in.type_id);
                metal_attrib_info ainfo{};
                ainfo.name = in.name;
                ainfo.location = static_cast<std::int32_t>(vcomp.get_decoration(in.id, spv::DecorationLocation));
                ainfo.var_type = spirv_type_to_shader_var_type(itype);
                ainfo.array_size = (!itype.array.empty() && itype.array[0] > 0) ? static_cast<std::int32_t>(itype.array[0]) : 1;
                attrib_name_map_.emplace(ainfo.name, ainfo.location);
                attributes_.push_back(std::move(ainfo));
            }

            // 反射顶点 UBO 成员
            for (const auto &ub : vres.uniform_buffers) {
                const auto &utype = vcomp.get_type(ub.base_type_id);
                const std::size_t ub_size = vcomp.get_declared_struct_size(utype);
                if (ub_size > vert_ub_data_.size()) {
                    vert_ub_data_.resize(ub_size, 0);
                }
                reflect_ubo_struct_recursive(vcomp, utype, "", 0, true, uniforms_, uniform_name_map_);
            }

            // 反射片元 UBO 成员
            const auto fres = fcomp.get_shader_resources();
            for (const auto &ub : fres.uniform_buffers) {
                const auto &utype = fcomp.get_type(ub.base_type_id);
                const std::size_t ub_size = fcomp.get_declared_struct_size(utype);
                if (ub_size > frag_ub_data_.size()) {
                    frag_ub_data_.resize(ub_size, 0);
                }
                reflect_ubo_struct_recursive(fcomp, utype, "", 0, false, uniforms_, uniform_name_map_);
            }

            // 反射顶点/片元采样器，并显式绑定 MSL texture/sampler 槽位，避免死代码消除导致槽位漂移
            auto reflect_samplers = [&](spirv_cross::CompilerMSL &comp, const auto &samplers, bool is_vertex) {
                for (const auto &s : samplers) {
                    const auto &stype = comp.get_type(s.type_id);
                    const std::int32_t tex_binding = static_cast<std::int32_t>(comp.get_decoration(s.id, spv::DecorationBinding));
                    const std::uint32_t desc_set = comp.get_decoration(s.id, spv::DecorationDescriptorSet);

                    spirv_cross::MSLResourceBinding sbind{};
                    sbind.stage = is_vertex ? spv::ExecutionModelVertex : spv::ExecutionModelFragment;
                    sbind.desc_set = desc_set;
                    sbind.binding = static_cast<std::uint32_t>(tex_binding);
                    sbind.msl_texture = static_cast<std::uint32_t>(tex_binding);
                    sbind.msl_sampler = static_cast<std::uint32_t>(tex_binding);
                    comp.add_msl_resource_binding(sbind);

                    auto it = uniform_name_map_.find(s.name);
                    std::int32_t loc = -1;
                    if (it == uniform_name_map_.end()) {
                        loc = static_cast<std::int32_t>(uniforms_.size());
                        metal_uniform_info uinfo{};
                        uinfo.name = s.name;
                        uinfo.location = loc;
                        uinfo.var_type = spirv_type_to_shader_var_type(stype);
                        uinfo.array_size = (!stype.array.empty() && stype.array[0] > 0) ? static_cast<std::int32_t>(stype.array[0]) : 1;
                        uinfo.is_sampler = true;
                        uinfo.bound_texture_slot = tex_binding;
                        uniforms_.push_back(std::move(uinfo));
                        uniform_name_map_.emplace(s.name, loc);
                    } else {
                        loc = it->second;
                    }
                    if (is_vertex) {
                        uniforms_[static_cast<std::size_t>(loc)].vert_tex_binding = tex_binding;
                    } else {
                        uniforms_[static_cast<std::size_t>(loc)].frag_tex_binding = tex_binding;
                    }
                }
            };

            reflect_samplers(vcomp, vres.sampled_images, true);
            reflect_samplers(fcomp, fres.sampled_images, false);

            vert_msl = vcomp.compile();
            frag_msl = fcomp.compile();
        } catch (const std::exception &ex) {
            if (link_log) *link_log = ex.what();
            LOG_ERROR(DRIVER_GRAPHICS, "SPIRV-Cross MSL translation failed: {}", ex.what());
            return false;
        }

        // 编译生成的 MSL 到 MTLLibrary / MTLFunction
        auto compile_msl_stage = [&](const std::string &msl, void *&out_lib, void *&out_func, const char *stage_name) -> bool {
            NSString *ns_src = [[NSString alloc] initWithBytes:msl.data() length:msl.size() encoding:NSUTF8StringEncoding];
            if (!ns_src) {
                return false;
            }
            NSError *err = nil;
            id<MTLLibrary> lib = [device newLibraryWithSource:ns_src options:nil error:&err];
            [ns_src release];

            if (!lib) {
                const char *err_str = err ? [[err localizedDescription] UTF8String] : "unknown error";
                if (link_log && err_str) {
                    *link_log = err_str;
                }
                LOG_ERROR(DRIVER_GRAPHICS, "Metal {} MSL compile failed: {}", stage_name, err_str ? err_str : "unknown");
                return false;
            }

            id<MTLFunction> fn = [lib newFunctionWithName:@"main0"];
            if (!fn && [[lib functionNames] count] > 0) {
                fn = [lib newFunctionWithName:[lib functionNames][0]];
            }
            if (!fn) {
                [lib release];
                if (link_log) *link_log = "Missing entry function in compiled MSL library";
                return false;
            }

            out_lib = (void *)lib;
            out_func = (void *)fn;
            return true;
        };

        if (!compile_msl_stage(vert_msl, vertex_library_, vertex_function_, "vertex") ||
            !compile_msl_stage(frag_msl, fragment_library_, fragment_function_, "fragment")) {
            release_functions();
            return false;
        }

        build_metadata_blob();
        return true;
#else
        if (link_log) {
            *link_log = "Metal backend built without glslang/SPIRV-Cross support";
        }
        return false;
#endif
    }

    bool metal_shader_program::use(graphics_driver *driver) {
        auto *mtl_drv = static_cast<metal_graphics_driver *>(driver);
        mtl_drv->set_active_program(this);
        return true;
    }

    std::optional<int> metal_shader_program::get_uniform_location(const std::string &name) {
        auto it = uniform_name_map_.find(name);
        if (it != uniform_name_map_.end()) {
            return it->second;
        }
        // 兼容 "arr[0]" 查询
        if (name.size() > 3 && name.compare(name.size() - 3, 3, "[0]") == 0) {
            auto it2 = uniform_name_map_.find(name.substr(0, name.size() - 3));
            if (it2 != uniform_name_map_.end()) {
                return it2->second;
            }
        }
        return std::nullopt;
    }

    std::optional<int> metal_shader_program::get_attrib_location(const std::string &name) {
        auto it = attrib_name_map_.find(name);
        if (it != attrib_name_map_.end()) {
            return it->second;
        }
        return std::nullopt;
    }

    void *metal_shader_program::get_metadata() {
        if (metadata_blob_.empty()) {
            build_metadata_blob();
        }
        return metadata_blob_.data();
    }

    void metal_shader_program::set_uniform(const std::int32_t location, const shader_var_type var_type,
        const std::uint8_t *data, const std::size_t byte_size) {
        if (location < 0 || static_cast<std::size_t>(location) >= uniforms_.size() || !data || byte_size == 0) {
            return;
        }

        auto &u = uniforms_[static_cast<std::size_t>(location)];
        if (u.is_sampler) {
            if (byte_size >= sizeof(std::int32_t)) {
                std::int32_t slot = 0;
                std::memcpy(&slot, data, sizeof(slot));
                u.bound_texture_slot = slot;
            }
            return;
        }

#ifdef EKA2L1_METAL_HAS_SPIRV_CROSS
        if (u.vert_offset >= 0) {
            write_uniform_to_ub(vert_ub_data_, u.vert_offset, u.vert_array_stride, u.vert_matrix_stride,
                var_type, u.array_size, data, byte_size);
        }
        if (u.frag_offset >= 0) {
            write_uniform_to_ub(frag_ub_data_, u.frag_offset, u.frag_array_stride, u.frag_matrix_stride,
                var_type, u.array_size, data, byte_size);
        }
#endif
    }

    void metal_shader_program::set_texture_slot(const std::int32_t location, const std::int32_t tex_slot) {
        if (location < 0 || static_cast<std::size_t>(location) >= uniforms_.size()) {
            return;
        }
        uniforms_[static_cast<std::size_t>(location)].bound_texture_slot = tex_slot;
    }
}
