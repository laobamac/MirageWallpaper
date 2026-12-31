//
//  ShaderCompiler.cpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

#include <rstd/macro.hpp>
#include <spirv_reflect.h>

#include <glslang/Public/ShaderLang.h>
#include <glslang/Public/ResourceLimits.h>
#include <SPIRV/GlslangToSpv.h>

#include <array>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <unordered_set>
#include <unistd.h>

#include "Utils/Sha.hpp"
module sr.shader_compile;
import sr.core;
import sr.types;
import rstd.log;
import rstd.cppstd;

using namespace sr;
using namespace sr::shader;

namespace
{
bool StripMetalReservedLocalNames(std::vector<unsigned int>& code) {
    constexpr std::size_t header_words = 5;
    constexpr std::array<std::string_view, 11> reserved_names {
        "and", "and_eq", "bitand", "bitor", "compl", "not", "not_eq", "or", "or_eq", "xor",
        "xor_eq"
    };
    if (code.size() < header_words || code[0] != SpvMagicNumber) return false;

    std::unordered_set<unsigned int> local_ids;
    for (std::size_t offset = header_words; offset < code.size();) {
        const auto count = code[offset] >> SpvWordCountShift;
        const auto opcode = code[offset] & SpvOpCodeMask;
        if (count == 0 || count > code.size() - offset) return false;
        if ((opcode == SpvOpVariable && count >= 4 &&
             code[offset + 3] == SpvStorageClassFunction) ||
            (opcode == SpvOpFunctionParameter && count >= 3)) {
            local_ids.insert(code[offset + 2]);
        }
        offset += count;
    }

    std::size_t output = header_words;
    for (std::size_t offset = header_words; offset < code.size();) {
        const auto count = code[offset] >> SpvWordCountShift;
        const auto opcode = code[offset] & SpvOpCodeMask;
        bool strip = false;
        if (opcode == SpvOpName && count >= 3 && local_ids.contains(code[offset + 1])) {
            const auto* name = reinterpret_cast<const char*>(code.data() + offset + 2);
            const auto* end = static_cast<const char*>(
                std::memchr(name, '\0', (count - 2) * sizeof(unsigned int)));
            if (end == nullptr) return false;
            const std::string_view identifier(name, static_cast<std::size_t>(end - name));
            strip = std::ranges::find(reserved_names, identifier) != reserved_names.end();
        }
        if (! strip) {
            if (output != offset)
                std::memmove(code.data() + output, code.data() + offset,
                             count * sizeof(unsigned int));
            output += count;
        }
        offset += count;
    }
    code.resize(output);
    return true;
}

// Open a diagnostics dump for writing without ever following a symlink and
// without reusing an existing inode.
//
// The dump names below are derived from shader text that ships inside the
// wallpaper package, so a package author knows them in advance and can trigger
// the write on demand (any shader that fails to compile). With plain
// fopen(..,"wb") a pre-planted symlink at that path turns the dump into an
// arbitrary-file overwrite with attacker-chosen content (CWE-59 / CWE-377).
// O_EXCL | O_NOFOLLOW makes both cases a clean failure instead.
std::FILE* openDumpFileExclusive(const std::string& path) {
    int fd = ::open(path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return nullptr;
    std::FILE* file = ::fdopen(fd, "wb");
    if (file == nullptr) ::close(fd);
    return file;
}

// Spill a payload to <tmp>/<sha1> for post-mortem inspection. Returns the
// written path so callers can mention it in the error message.
std::string logToTmpfileWithSha1(std::span<const char> in) {
    std::string           name   = utils::genSha1(in);
    std::filesystem::path fspath = std::filesystem::temp_directory_path() / name;
    std::string           path   = fspath.native();
    // An existing entry is never overwritten. The name is a content hash, so
    // a dump this process already wrote holds exactly the same bytes; anything
    // else at that path is not ours to clobber.
    auto* file = openDumpFileExclusive(path);
    if (! file) {
        rstd_warn("could not write shader dump to {}", path);
        return path;
    }
    std::fwrite(in.data(), 1, in.size(), file);
    std::fputc('\n', file);
    std::fclose(file);
    return path;
}

// Per-process directory for SCENERENDERER_DUMP_SPIRV output. mkdtemp creates
// it atomically with mode 0700 and an unpredictable name, so the dumps written
// into it cannot be redirected. Empty string means "unavailable" and disables
// dumping for this run.
const std::string& spirvDumpDir() {
    static const std::string dir = []() -> std::string {
        std::string tmpl =
            (std::filesystem::temp_directory_path() / "sr_spirv_dump_XXXXXX").native();
        std::vector<char> buf(tmpl.begin(), tmpl.end());
        buf.push_back('\0');
        if (::mkdtemp(buf.data()) == nullptr) return {};
        return std::string(buf.data());
    }();
    return dir;
}

inline sr::ShaderType FromSpvStage(SpvReflectShaderStageFlagBits s) {
    switch (s) {
    case SPV_REFLECT_SHADER_STAGE_VERTEX_BIT: return ShaderType::VERTEX;
    case SPV_REFLECT_SHADER_STAGE_FRAGMENT_BIT: return ShaderType::FRAGMENT;
    case SPV_REFLECT_SHADER_STAGE_GEOMETRY_BIT: return ShaderType::GEOMETRY;
    default: rstd_assert(false); return ShaderType::VERTEX;
    }
}

template<typename VEC, typename FUNC>
bool EnumAllRef(VEC& vec, FUNC&& func) {
    unsigned count { 0 };
    auto     result = func(&count, nullptr);
    if (result != SPV_REFLECT_RESULT_SUCCESS) return false;
    vec.resize(count);
    result = func(&count, vec.data());
    return result == SPV_REFLECT_RESULT_SUCCESS;
}

inline EShLanguage ToEShLanguage(sr::ShaderType s) {
    switch (s) {
    case ShaderType::VERTEX: return EShLangVertex;
    case ShaderType::FRAGMENT: return EShLangFragment;
    case ShaderType::GEOMETRY: return EShLangGeometry;
    }
    rstd_assert(false);
    return EShLangVertex;
}

inline const char* DefaultEntryName(SourceLang lang, sr::ShaderType s) {
    if (lang == SourceLang::Glsl) return "main";
    switch (s) {
    case ShaderType::VERTEX: return "main_vs";
    case ShaderType::FRAGMENT: return "main_ps";
    case ShaderType::GEOMETRY: return "main_gs";
    }
    return "main";
}

void FillUniformSlotShape(const SpvReflectBlockVariable&   unif,
                          ShaderReflected::BlockedUniform& out) {
    const auto* ty = unif.type_description;
    if (ty == nullptr || unif.size == 0) return;

    const std::size_t scalar_bytes =
        unif.numeric.scalar.width != 0 ? unif.numeric.scalar.width / 8u : 4u;
    if (scalar_bytes == 0) return;

    std::size_t elem_count  = 1;
    std::size_t elem_stride = unif.size;
    if (unif.array.dims_count > 0 && unif.array.stride != 0) {
        for (u32 i = 0; i < unif.array.dims_count; ++i) {
            elem_count *= unif.array.dims[i];
        }
        elem_stride = unif.array.stride;
    }
    if (elem_count == 0 || elem_stride == 0) return;

    if ((ty->type_flags & SPV_REFLECT_TYPE_FLAG_MATRIX) != 0 && unif.numeric.matrix.stride != 0) {
        const std::size_t matrix_stride = unif.numeric.matrix.stride;
        const std::size_t majors        = elem_stride / matrix_stride;
        const std::size_t scalars       = (std::size_t)unif.numeric.matrix.column_count *
                                    (std::size_t)unif.numeric.matrix.row_count;
        if (majors == 0 || scalars == 0 || scalars % majors != 0) return;
        out.slot_count   = elem_count * majors;
        out.slot_stride  = matrix_stride;
        out.slot_payload = (scalars / majors) * scalar_bytes;
        return;
    }

    if ((ty->type_flags & SPV_REFLECT_TYPE_FLAG_STRUCT) != 0) return;

    const std::size_t components = (ty->type_flags & SPV_REFLECT_TYPE_FLAG_VECTOR) != 0
                                       ? std::max(1u, unif.numeric.vector.component_count)
                                       : 1u;
    out.slot_count               = elem_count;
    out.slot_stride              = elem_stride;
    out.slot_payload             = components * scalar_bytes;
}

} // namespace

bool sr::shader::Reflect(std::span<const std::vector<unsigned>> codes, ShaderReflected& ref) {
    ref = {};
    const auto scalar = [](const auto* type) {
        if (type->type_flags & SPV_REFLECT_TYPE_FLAG_BOOL) return Scalar::Boolean;
        if (type->type_flags & SPV_REFLECT_TYPE_FLAG_INT)
            return type->traits.numeric.scalar.signedness ? Scalar::Signed : Scalar::Unsigned;
        return Scalar::Float;
    };
    for (const auto& code : codes) {
        spv_reflect::ShaderModule module(code, SPV_REFLECT_MODULE_FLAG_NO_COPY);
        if (module.GetResult() != SPV_REFLECT_RESULT_SUCCESS) return false;
        const auto stage = FromSpvStage(module.GetShaderStage());
        std::vector<SpvReflectDescriptorBinding*> bindings;
        if (!EnumAllRef(bindings, [&](auto&&... args) {
                return module.EnumerateDescriptorBindings(args...);
            })) return false;
        for (const auto* resource : bindings) {
            const auto& b = *resource;
            if (!b.accessed || b.descriptor_type != SPV_REFLECT_DESCRIPTOR_TYPE_UNIFORM_BUFFER)
                continue;
            const auto& block = b.block;
            const char* name = block.name && *block.name ? block.name :
                               b.type_description ? b.type_description->type_name : nullptr;
            if (!name || block.size == 0 || block.size > 65536) return false;
            auto existing = std::find_if(ref.blocks.begin(), ref.blocks.end(),
                                         [&](const auto& v) { return v.name == name; });
            if (existing == ref.blocks.end()) {
                if (ref.blocks.size() >= 8) return false;
                unsigned index = 0;
                if (std::string_view(name) != "ww_Uniforms") {
                    index = 1;
                    for (const auto& other : ref.blocks)
                        index = std::max(index, other.index + 1);
                }
                if (index >= 8) return false;
                ref.blocks.push_back({ .index = index, .size = block.size, .name = name });
                existing = std::prev(ref.blocks.end());
            } else if (existing->size != block.size) return false;
            for (unsigned i = 0; i < block.member_count; ++i) {
                const auto& member = block.members[i];
                if (!member.name || !member.type_description || member.offset > block.size ||
                    member.size > block.size - member.offset) return false;
                ShaderReflected::BlockedUniform field {
                    .block_index = existing->index,
                    .scalar = scalar(member.type_description),
                    .row_major = (member.decoration_flags & SPV_REFLECT_DECORATION_ROW_MAJOR) != 0,
                    .offset = member.offset,
                    .size = member.size
                };
                FillUniformSlotShape(member, field);
                auto [it, inserted] = existing->member_map.emplace(member.name, field);
                if (!inserted && (it->second.offset != field.offset || it->second.size != field.size ||
                    it->second.scalar != field.scalar || it->second.row_major != field.row_major ||
                    it->second.slot_count != field.slot_count || it->second.slot_stride != field.slot_stride ||
                    it->second.slot_payload != field.slot_payload))
                    return false;
            }
        }
        if (stage != ShaderType::VERTEX) continue;
        std::vector<SpvReflectInterfaceVariable*> inputs;
        if (!EnumAllRef(inputs, [&](auto&&... args) {
                return module.EnumerateInputVariables(args...);
            })) return false;
        for (auto* input : inputs) {
            if (input->decoration_flags & SPV_REFLECT_DECORATION_BUILT_IN) continue;
            if (!input->name || !input->type_description || input->location >= 31) return false;
            std::string_view name = input->name;
            if (auto dot = name.rfind('.'); dot != std::string_view::npos) name.remove_prefix(dot + 1);
            auto field = ShaderReflected::Input {
                input->location, std::max(1u, input->numeric.vector.component_count),
                scalar(input->type_description)
            };
            if (!ref.input_location_map.emplace(std::string(name), field).second) return false;
        }
    }
    return true;
}

namespace
{
struct CompilerProcess {
    CompilerProcess() { glslang::InitializeProcess(); }
    ~CompilerProcess() { glslang::FinalizeProcess(); }
};

void EnsureCompiler() {
    static CompilerProcess process;
}

void ConfigureShader(glslang::TShader& shader, SourceLang lang,
                     const char* entry) {
    glslang::EShSource src_lang =
        (lang == SourceLang::Hlsl) ? glslang::EShSourceHlsl : glslang::EShSourceGlsl;
    shader.setEnvInput(src_lang, shader.getStage(), glslang::EShClientVulkan, 100);
    shader.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_1);
    shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_3);
    shader.setEntryPoint(entry);
    shader.setSourceEntryPoint(entry);
    shader.setAutoMapLocations(false);
    shader.setAutoMapBindings(false);
    shader.setEnvInputVulkanRulesRelaxed();
}

constexpr EShMessages kCompileMessages =
    static_cast<EShMessages>(EShMsgSpvRules | EShMsgVulkanRules | EShMsgRelaxedErrors |
                             EShMsgSuppressWarnings | EShMsgKeepUncalled);

} // namespace

bool sr::shader::Preprocess(std::string_view src, ShaderType stage, SourceLang lang,
                             std::string& out) {
    EnsureCompiler();
    glslang::TShader shader(ToEShLanguage(stage));
    std::string      src_copy(src);
    const char*      data = src_copy.c_str();
    const int        len  = (int)src_copy.size();
    const char*      name = "ww";
    shader.setStringsWithLengthsAndNames(&data, &len, &name, 1);
    ConfigureShader(shader, lang, DefaultEntryName(lang, stage));

    const int                        default_version = 110;
    const EProfile                   profile         = ECoreProfile;
    const bool                       forward_compat  = false;
    glslang::TShader::ForbidIncluder includer;

    std::string preprocessed;
    bool        ok = shader.preprocess(GetDefaultResources(),
                                       default_version,
                                       profile,
                                       false,
                                       forward_compat,
                                       kCompileMessages,
                                       &preprocessed,
                                       includer);
    if (! ok) {
        std::string tmp = logToTmpfileWithSha1(src);
        rstd_error("glslang(preprocess): {}", shader.getInfoLog());
        rstd_error("shader source is at {}", tmp);
        return false;
    }
    out = std::move(preprocessed);
    return true;
}

bool sr::shader::CompileAndLinkShaderUnits(std::span<const ShaderCompUnit> compUnits,
                                            const ShaderCompOpt&            opt,
                                            std::vector<Uni_ShaderSpv>&     spvs) {
    EnsureCompiler();
    spvs.clear();
    spvs.reserve(compUnits.size());

    for (const auto& unit : compUnits) {
        const std::string entry_str =
            unit.entry_point.empty() ? DefaultEntryName(unit.lang, unit.stage) : unit.entry_point;
        const char* entry = entry_str.c_str();

        glslang::TShader shader(ToEShLanguage(unit.stage));
        const char*      data = unit.src.c_str();
        const int        len  = (int)unit.src.size();
        const char*      name = "ww";
        shader.setStringsWithLengthsAndNames(&data, &len, &name, 1);
        ConfigureShader(shader, unit.lang, entry);

        const int                        default_version = 110;
        const EProfile                   profile         = ECoreProfile;
        const bool                       forward_compat  = false;
        glslang::TShader::ForbidIncluder includer;

        if (! shader.parse(GetDefaultResources(),
                           default_version,
                           profile,
                           false,
                           forward_compat,
                           kCompileMessages,
                           includer)) {
            std::string tmp = logToTmpfileWithSha1(unit.src);
            // Strip WARNING lines; EShMsgSuppressWarnings doesn't actually
            // omit them from the info log on this glslang build.
            std::string log = shader.getInfoLog();
            std::string filtered;
            for (std::size_t i = 0, e = log.size(); i < e;) {
                std::size_t nl = log.find('\n', i);
                if (nl == std::string::npos) nl = e;
                std::string_view line(log.data() + i, nl - i);
                if (line.find("WARNING") == std::string_view::npos) {
                    filtered.append(line);
                    filtered.push_back('\n');
                }
                i = nl + 1;
            }
            rstd_error("glslang(parse): {}", filtered);
            if (const char* d = shader.getInfoDebugLog(); d && d[0])
                rstd_error("glslang(parse debug): {}", d);
            rstd_error("shader source is at {}", tmp);
            return false;
        }

        glslang::TProgram program;
        program.addShader(&shader);
        if (! program.link(kCompileMessages)) {
            std::string tmp = logToTmpfileWithSha1(unit.src);
            rstd_error("glslang(link): {}", program.getInfoLog());
            rstd_error("shader source is at {}", tmp);
            return false;
        }

        glslang::TIntermediate* intermediate = program.getIntermediate(ToEShLanguage(unit.stage));
        if (! intermediate) {
            rstd_error("glslang(intermediate): no intermediate for stage");
            return false;
        }

        glslang::SpvOptions spv_opts;
        spv_opts.validate          = true;
        spv_opts.generateDebugInfo = false;
        spv_opts.disableOptimizer  = ! opt.optimize;
        spv::SpvBuildLogger logger;

        Uni_ShaderSpv spv = std::make_unique<ShaderSpv>();
        spv->stage        = unit.stage;
        spv->entry_point  = entry_str;
        glslang::GlslangToSpv(*intermediate, spv->spirv, &logger, &spv_opts);

        if (auto msgs = logger.getAllMessages(); ! msgs.empty()) {
            rstd_warn("glslang(spv): {}", msgs);
        }
        if (spv->spirv.empty()) {
            rstd_error("glslang(spv): no SPIR-V output produced");
            return false;
        }
        if (! StripMetalReservedLocalNames(spv->spirv)) {
            rstd_error("invalid SPIR-V while normalizing Metal local identifiers");
            return false;
        }

        if (std::getenv("SCENERENDERER_DUMP_SPIRV") && ! spirvDumpDir().empty()) {
            static std::atomic<int> dump_idx { 0 };
            std::string base =
                spirvDumpDir() + "/sr_dump_" + std::to_string(dump_idx++) + "_" + entry_str;
            std::string spv_path = base + ".spv";
            std::string src_path = base + ".glsl";
            if (auto* f = openDumpFileExclusive(spv_path)) {
                std::fwrite(spv->spirv.data(), sizeof(u32), spv->spirv.size(), f);
                std::fclose(f);
            }
            if (auto* f = openDumpFileExclusive(src_path)) {
                std::fwrite(unit.src.data(), 1, unit.src.size(), f);
                std::fclose(f);
            }
            rstd_info("dumped SPIR-V + source: {}.{{spv,glsl}}", base);
        }

        spvs.emplace_back(std::move(spv));
    }

    return true;
}
