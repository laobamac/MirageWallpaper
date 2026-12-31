//
//  MetalTranslator.cpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

#include <spirv_cross/spirv_msl.hpp>
#include "Utils/Sha.hpp"
#include <charconv>
#include <rstd/macro.hpp>
#include <map>
#include <mutex>
#include <stdexcept>

module sr.shader_compile;
import sr.core;
import sr.types;
import rstd.cppstd;
import rstd.log;

namespace sr::shader {
namespace {
using namespace spirv_cross;

struct Varying {
    SPIRType::BaseType scalar;
    unsigned width;
    unsigned components;
    unsigned locations;
    bool flat;
    bool linear;
    bool operator==(const Varying&) const = default;
};

unsigned TextureIndex(std::string_view name) {
    if (name.ends_with("_ww_sampler")) name.remove_suffix(11);
    if (!name.starts_with("g_Texture")) throw std::runtime_error("unrecognized texture");
    name.remove_prefix(9);
    unsigned value {};
    const auto [end, error] = std::from_chars(name.data(), name.data() + name.size(), value);
    if (error != std::errc() || end != name.data() + name.size() || value >= 16)
        throw std::runtime_error("invalid texture slot");
    return value;
}

unsigned ArrayCount(const SPIRType& type) {
    unsigned count = 1;
    for (unsigned i = 0; i < type.array.size(); ++i) {
        if (!type.array_size_literal[i] || !type.array[i] || type.array[i] > 32 / count)
            throw std::runtime_error("unsupported resource array");
        count *= type.array[i];
    }
    return count;
}

bool CanOptimizeMath(const CompilerMSL& compiler, std::span<const unsigned> code) {
    const uint32_t required = spv::FPFastMathModeNSZMask | spv::FPFastMathModeAllowRecipMask |
        spv::FPFastMathModeAllowReassocMask | spv::FPFastMathModeAllowContractMask |
        spv::FPFastMathModeNotNaNMask | spv::FPFastMathModeNotInfMask;
    if ((compiler.get_fp_fast_math_flags(true) & required) != required) return false;
    for (size_t offset = 5; offset < code.size();) {
        const unsigned count = code[offset] >> spv::WordCountShift;
        const unsigned op = code[offset] & spv::OpCodeMask;
        if (!count || count > code.size() - offset) throw std::runtime_error("malformed instruction");
        if (op == spv::OpIsInf || op == spv::OpIsNan || op == spv::OpIsFinite ||
            op == spv::OpIsNormal || (op == spv::OpDecorate && count >= 3 &&
            code[offset + 2] == spv::DecorationNoContraction)) return false;
        offset += count;
    }
    return true;
}

void TranslateStage(const std::vector<unsigned>& code, ShaderType stage, Program& program,
                    std::map<unsigned, Varying>& varyings) {
    CompilerMSL compiler(code);
    auto options = compiler.get_msl_options();
    options.platform = CompilerMSL::Options::macOS;
    options.set_msl_version(3, 1);
    compiler.set_msl_options(options);
    auto common = compiler.get_common_options();
    common.vertex.flip_vert_y = false;
    common.vertex.fixup_clipspace = false;
    compiler.set_common_options(common);
    const bool vertex = stage == ShaderType::VERTEX;
    const auto model = vertex ? spv::ExecutionModelVertex : spv::ExecutionModelFragment;
    const auto entries = compiler.get_entry_points_and_stages();
    if (entries.size() != 1 || entries.front().execution_model != model)
        throw std::runtime_error("unexpected stage");
    const auto& entry = entries.front().name;
    compiler.set_entry_point(entry, model);
    auto active = compiler.get_active_interface_variables();
    const auto resources = compiler.get_shader_resources(active);
    compiler.set_enabled_interface_variables(std::move(active));
    for (const auto& resource : vertex ? resources.stage_outputs : resources.stage_inputs) {
        const auto& type = compiler.get_type(resource.type_id);
        unsigned location = compiler.get_decoration(resource.id, spv::DecorationLocation);
        Varying io { type.basetype, type.width, type.vecsize, type.columns * ArrayCount(type),
                     compiler.has_decoration(resource.id, spv::DecorationFlat),
                     compiler.has_decoration(resource.id, spv::DecorationNoPerspective) };
        for (unsigned i = 0; i < io.locations; ++i) {
            if (vertex) {
                if (!varyings.emplace(location + i, io).second)
                    throw std::runtime_error("overlapping vertex outputs");
            } else if (!varyings.contains(location + i) || varyings.at(location + i) != io) {
                throw std::runtime_error("incompatible varying at " + std::to_string(location + i));
            }
        }
    }

    struct Remap { unsigned id, index; };
    std::vector<Remap> remaps;
    auto bind = [&](const Resource& resource, ResourceKind kind) {
        const auto& type = compiler.get_type(resource.type_id);
        Binding binding { .name = resource.name, .kind = kind, .stage = stage,
                          .count = ArrayCount(type) };
        if (kind == ResourceKind::Uniform) {
            auto& blocks = program.layout.blocks;
            auto block = std::find_if(blocks.begin(), blocks.end(),
                                      [&](const auto& v) { return v.name == resource.name; });
            if (block == blocks.end() || binding.count != 1)
                throw std::runtime_error("uniform layout unavailable");
            binding.index = block->index;
        } else {
            binding.index = TextureIndex(resource.name);
            if (binding.index + binding.count > 16) throw std::runtime_error("resource slot overflow");
            if (kind == ResourceKind::Texture) {
                if (type.image.arrayed || type.image.ms)
                    throw std::runtime_error("unsupported image layout");
                switch (type.image.dim) {
                case spv::Dim2D:
                    if (type.image.depth) binding.shape = TextureShape::Depth2D;
                    break;
                case spv::Dim3D: binding.shape = TextureShape::Volume; break;
                case spv::DimCube: binding.shape = TextureShape::Cube; break;
                default: throw std::runtime_error("unsupported texture dimension");
                }
            }
        }
        for (const auto& prior : program.layout.bindings) {
            if (prior.stage == stage && prior.kind == kind &&
                prior.index < binding.index + binding.count && binding.index < prior.index + prior.count)
                throw std::runtime_error("overlapping Metal bindings");
        }
        MSLResourceBinding mapping {};
        mapping.stage = model;
        mapping.desc_set = compiler.get_decoration(resource.id, spv::DecorationDescriptorSet);
        mapping.binding = resource.id;
        compiler.set_decoration(resource.id, spv::DecorationBinding, mapping.binding);
        mapping.msl_buffer = mapping.msl_texture = mapping.msl_sampler = binding.index;
        mapping.count = binding.count;
        compiler.add_msl_resource_binding(mapping);
        remaps.push_back({ resource.id, binding.index });
        program.layout.bindings.push_back(std::move(binding));
    };
    for (const auto& r : resources.uniform_buffers) bind(r, ResourceKind::Uniform);
    for (const auto& r : resources.separate_images) bind(r, ResourceKind::Texture);
    for (const auto& r : resources.separate_samplers) bind(r, ResourceKind::Sampler);
    if (!resources.sampled_images.empty() || !resources.storage_buffers.empty() ||
        !resources.storage_images.empty() || !resources.push_constant_buffers.empty())
        throw std::runtime_error("unsupported material resource");

    auto& output = vertex ? program.vertex : program.fragment;
    output.fast_math = CanOptimizeMath(compiler, code);
    output.source = compiler.compile();
    output.entry = compiler.get_cleansed_entry_point_name(entry, model);
    for (auto remap : remaps) {
        if (compiler.get_automatic_msl_resource_binding(remap.id) != remap.index)
            throw std::runtime_error("MSL index mismatch");
    }
}

std::shared_ptr<const Program> CreateBuiltin(Builtin kind) {
    auto program = std::make_shared<Program>();
    program->builtin = kind;
    auto& layout = program->layout;
    auto& block = layout.blocks.emplace_back();
    block.name = "ww_Uniforms";
    layout.input_location_map["a_Position"] = { 0, 3 };
    if (kind == Builtin::Color) {
        program->key = "mirage.color";
        program->vertex.entry = "grade_vertex";
        program->fragment.entry = "grade_fragment";
        layout.input_location_map["a_TexCoord"] = { 1, 2 };
        block.size = 16;
        block.member_map["g_MirageColor"] = { .offset = 0, .size = 16 };
    } else {
        block.member_map["g_ModelViewProjectionMatrix"] = { .offset = 0, .size = 64 };
        if (kind == Builtin::Text) {
            program->key = "mirage.text";
            program->vertex.entry = "text_vertex";
            program->fragment.entry = "text_fragment";
            layout.input_location_map["a_TexCoord"] = { 1, 2 };
            layout.input_location_map["a_Color"] = { 2, 4 };
            block.size = 80;
            block.member_map["g_Alpha"] = { .offset = 64, .size = 4 };
        } else {
            program->key = "mirage.text.background";
            program->vertex.entry = "background_vertex";
            program->fragment.entry = "background_fragment";
            block.size = 128;
            block.member_map["g_EffectModelViewProjectionMatrix"] = { .offset = 64, .size = 64 };
        }
    }
    layout.bindings.push_back({ block.name, ResourceKind::Uniform,
                                kind == Builtin::Color ? ShaderType::FRAGMENT : ShaderType::VERTEX, 0 });
    layout.bindings.push_back({ "g_Texture0", ResourceKind::Texture, ShaderType::FRAGMENT, 0 });
    layout.bindings.push_back({ "g_Texture0_sampler", ResourceKind::Sampler, ShaderType::FRAGMENT, 0 });
    return program;
}
}

std::shared_ptr<const Program> Translate(std::span<const std::vector<unsigned>> codes) {
    if (codes.size() != 2) {
        rstd_error("Metal materials require vertex and fragment stages");
        return {};
    }
    std::string key = "6c09849f-msl31-v2";
    for (const auto& code : codes) {
        if (code.size() < 5) return {};
        key += utils::genSha1({ reinterpret_cast<const char*>(code.data()), code.size() * 4 });
    }
    static std::mutex mutex;
    static std::unordered_map<std::string, std::shared_ptr<const Program>> cache;
    {
        std::lock_guard lock(mutex);
        if (auto it = cache.find(key); it != cache.end()) return it->second;
    }
    try {
        auto program = std::make_shared<Program>();
        program->key = key;
        if (!Reflect(codes, program->layout)) throw std::runtime_error("invalid reflection");
        std::map<unsigned, Varying> varyings;
        TranslateStage(codes[0], ShaderType::VERTEX, *program, varyings);
        TranslateStage(codes[1], ShaderType::FRAGMENT, *program, varyings);
        std::lock_guard lock(mutex);
        if (cache.size() >= 256) cache.erase(cache.begin());
        return cache.emplace(std::move(key), std::move(program)).first->second;
    } catch (const std::exception& error) {
        rstd_error("Metal translation {}: {}", key, error.what());
        return {};
    }
}

std::shared_ptr<const Program> BuiltinProgram(Builtin kind) {
    static const auto text = CreateBuiltin(Builtin::Text);
    static const auto background = CreateBuiltin(Builtin::TextBackground);
    static const auto color = CreateBuiltin(Builtin::Color);
    switch (kind) {
    case Builtin::Text: return text;
    case Builtin::TextBackground: return background;
    case Builtin::Color: return color;
    default: return {};
    }
}
}
