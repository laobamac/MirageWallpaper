//
//  ShaderCompiler.cppm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

export module sr.shader_compile;
import sr.core;
import sr.types;
import rstd.cppstd;

export namespace sr::shader
{

// ---------- Spv.hpp ----------

struct ShaderSpv {
    std::string entry_point { "main" };
    ShaderType  stage;

    std::vector<unsigned int> spirv;
};

using Uni_ShaderSpv = std::unique_ptr<ShaderSpv>;

enum class Scalar { Float, Signed, Unsigned, Boolean };
enum class ResourceKind { Uniform, Texture, Sampler };
enum class TextureShape { Image2D, Depth2D, Volume, Cube };
enum class Builtin { None, Text, TextBackground, Color };

struct Binding {
    std::string name;
    ResourceKind kind;
    ShaderType stage;
    unsigned index;
    unsigned count { 1 };
    TextureShape shape { TextureShape::Image2D };
};

struct ShaderReflected {
    struct BlockedUniform {
        unsigned    block_index {};
        Scalar      scalar { Scalar::Float };
        bool        row_major {};
        unsigned    offset;
        std::size_t size { 0 };
        std::size_t num { 1 };
        std::size_t slot_count { 0 };
        std::size_t slot_stride { 0 };
        std::size_t slot_payload { 0 };
    };
    struct Block {
        unsigned    index {};
        unsigned    size;
        std::string name;

        // Hashed (not tree) map: UpdateUniform probes this once per uniform per
        // frame with a string_view; iteration order is never relied upon (the
        // two walk sites sort their own output / only check overlaps).
        HashMap<BlockedUniform> member_map;
    };
    std::vector<Block> blocks;

    std::vector<Binding> bindings;

    struct Input {
        unsigned location;
        unsigned components;
        Scalar   scalar { Scalar::Float };
    };
    Map<std::string, Input> input_location_map;
};

struct MetalStage {
    std::string entry;
    std::string source;
    bool fast_math {};
};

struct Program {
    ShaderReflected layout;
    Builtin builtin { Builtin::None };
    MetalStage vertex;
    MetalStage fragment;
    std::string key;
};

bool Reflect(std::span<const std::vector<unsigned int>>, ShaderReflected&);
std::shared_ptr<const Program> Translate(std::span<const std::vector<unsigned int>>);
std::shared_ptr<const Program> BuiltinProgram(Builtin);

enum class SourceLang : unsigned
{
    Glsl,
    Hlsl,
};

struct ShaderCompUnit {
    ShaderType  stage;
    std::string src;
    std::string entry_point; // if empty, "main" (GLSL) or "main_<stage>" (HLSL).
    SourceLang  lang { SourceLang::Glsl };
};

struct ShaderCompOpt {
    bool         optimize { false };
};

bool CompileAndLinkShaderUnits(std::span<const ShaderCompUnit> compUnits, const ShaderCompOpt& opt,
                               std::vector<Uni_ShaderSpv>& spvs);

// Expand every `#if`, `#include` and `#define` in `src` so downstream
// regex passes see only live declarations with macros already resolved
// (e.g. `g_Bones[BONECOUNT]` becomes `g_Bones[4]`, `#if SKINNING=0`
// blocks vanish entirely). `lang` selects glslang's GLSL vs HLSL
// preprocessor. On failure returns false and leaves `out` untouched.
bool Preprocess(std::string_view src, ShaderType stage, SourceLang lang, std::string& out);

} // namespace sr::shader
