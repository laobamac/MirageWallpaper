//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "ShaderRewriter.hpp"

#include "JsonCompat.hpp"
#include "MobileInternal.hpp"
#include "ZCompatBuiltins.hpp"

#include <algorithm>
#include <cctype>
#include <charconv>
#include <map>
#include <regex>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace mirage::mobile {

namespace {

void ReplaceAll(std::string& s, std::string_view from, std::string_view to) {
    if (from.empty()) return;
    size_t pos = 0;
    while ((pos = s.find(from, pos)) != std::string::npos) {
        s.replace(pos, from.size(), to);
        pos += to.size();
    }
}

bool ReplaceFirst(std::string& s, std::string_view from, std::string_view to) {
    size_t pos = s.find(from);
    if (pos == std::string::npos) return false;
    s.replace(pos, from.size(), to);
    return true;
}

std::optional<uint64_t> ParseUint64(std::string_view sv) noexcept {
    if (sv.empty()) return std::nullopt;
    uint64_t value = 0;
    const char* first = sv.data();
    const char* last = first + sv.size();
    auto [ptr, ec] = std::from_chars(first, last, value);
    if (ec != std::errc{} || ptr != last) return std::nullopt;
    return value;
}

std::optional<std::string> CheckZCompatOverride(
    std::string_view norm_path,
    uint64_t workshop_id,
    const std::optional<std::filesystem::path>& external_zcompat_dir) {
    // Split path segments.
    std::vector<std::string_view> parts;
    size_t start = 0;
    while (start <= norm_path.size()) {
        size_t slash = norm_path.find('/', start);
        if (slash == std::string_view::npos) {
            parts.push_back(norm_path.substr(start));
            break;
        }
        parts.push_back(norm_path.substr(start, slash - start));
        start = slash + 1;
    }
    if (parts.size() < 3) return std::nullopt;

    std::string_view file_name = parts.back();
    size_t dot = file_name.rfind('.');
    if (dot == std::string_view::npos) return std::nullopt;
    std::string ext = AsciiLower(file_name.substr(dot + 1));
    if (ext != "frag" && ext != "vert") return std::nullopt;

    std::string asset_id;
    if (parts.size() >= 4 && AsciiEqualsIgnoreCase(parts[parts.size() - 4], "workshop")) {
        asset_id = std::string(parts[parts.size() - 3]);
    } else if (AsciiEqualsIgnoreCase(parts[parts.size() - 3], "workshop")) {
        asset_id = std::string(parts[parts.size() - 2]);
    } else {
        return std::nullopt;
    }

    if (external_zcompat_dir.has_value() && IsSafeEntryName(asset_id)) {
        auto cfg_file = ResolveContainedFile(*external_zcompat_dir, asset_id + "/config.json");
        if (cfg_file) {
            try {
                auto raw = ReadFileBytes(*cfg_file, 1024ULL * 1024ULL);
                if (auto doc = ParseJsonLenient(raw); doc && doc->is_object()) {
                    uint64_t max_id = std::numeric_limits<uint64_t>::max();
                    if (auto it = doc->find("maximumprojectid"); it != doc->end()) {
                        if (it->is_string()) {
                            auto trimmed = TrimAscii(it->get_ref<const std::string&>());
                            if (auto parsed = ParseUint64(trimmed)) {
                                max_id = *parsed;
                            }
                        } else if (it->is_number_unsigned()) {
                            max_id = it->get<uint64_t>();
                        }
                    }
                    if (workshop_id <= max_id) {
                        if (auto tf = doc->find(ext); tf != doc->end() && tf->is_string()) {
                            auto target = ResolveContainedFile(
                                *external_zcompat_dir,
                                asset_id + "/" + tf->get_ref<const std::string&>());
                            if (target) {
                                auto content = ReadFileBytes(*target, 4ULL * 1024ULL * 1024ULL);
                                return std::string(content.begin(), content.end());
                            }
                        }
                    }
                }
            } catch (const ConvertError&) {
                // Fall back to built-in zcompat or original shader on external override I/O error.
            }
        }
    }

    if (asset_id == "2078835426" && workshop_id <= 9223372036854775807ULL) {
        return ext == "frag"
            ? std::string(kZCompat2078835426Frag)
            : std::string(kZCompat2078835426Vert);
    }
    if (asset_id == "2084198056" && workshop_id <= 2638335396ULL) {
        return ext == "frag"
            ? std::string(kZCompat2084198056Frag)
            : std::string(kZCompat2084198056Vert);
    }
    return std::nullopt;
}

enum class TokKind {
    Directive,
    Comment,
    StringLit,
    Ident,
    IntLit,
    FloatLit,
    HexLit,
    Symbol,
};

struct Token {
    TokKind kind = TokKind::Symbol;
    size_t start = 0;
    size_t length = 0;
};

bool IsIdentStart(char c) noexcept {
    unsigned char u = static_cast<unsigned char>(c);
    return std::isalpha(u) || c == '_';
}

bool IsIdentChar(char c) noexcept {
    unsigned char u = static_cast<unsigned char>(c);
    return std::isalnum(u) || c == '_';
}

bool IsDigitChar(char c) noexcept {
    return c >= '0' && c <= '9';
}

bool IsHexDigitChar(char c) noexcept {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

std::vector<Token> TokenizeShader(std::string_view src) {
    std::vector<Token> tokens;
    tokens.reserve(src.size() / 4);
    size_t i = 0;
    size_t n = src.size();
    bool line_start = true;

    while (i < n) {
        char c = src[i];
        if (c == '\n') {
            line_start = true;
            ++i;
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\r') {
            ++i;
            continue;
        }

        // Preprocessor directive at start of line (including backslash continuations).
        if (line_start && c == '#') {
            size_t start = i;
            ++i;
            while (i < n) {
                if (src[i] == '\\' && i + 1 < n && src[i + 1] == '\n') {
                    i += 2;
                    continue;
                }
                if (src[i] == '\n') break;
                ++i;
            }
            tokens.push_back(Token{TokKind::Directive, start, i - start});
            continue;
        }

        line_start = false;

        // Line comment.
        if (c == '/' && i + 1 < n && src[i + 1] == '/') {
            size_t start = i;
            i += 2;
            while (i < n && src[i] != '\n') ++i;
            tokens.push_back(Token{TokKind::Comment, start, i - start});
            continue;
        }

        // Block comment.
        if (c == '/' && i + 1 < n && src[i + 1] == '*') {
            size_t start = i;
            i += 2;
            while (i + 1 < n && (src[i] != '*' || src[i + 1] != '/')) ++i;
            i = std::min(i + 2, n);
            tokens.push_back(Token{TokKind::Comment, start, i - start});
            continue;
        }

        // Quoted string or char literal.
        if (c == '"' || c == '\'') {
            char quote = c;
            size_t start = i++;
            while (i < n) {
                if (src[i] == '\\' && i + 1 < n) {
                    i += 2;
                    continue;
                }
                if (src[i] == quote) {
                    ++i;
                    break;
                }
                ++i;
            }
            tokens.push_back(Token{TokKind::StringLit, start, i - start});
            continue;
        }

        // Identifier.
        if (IsIdentStart(c)) {
            size_t start = i++;
            while (i < n && IsIdentChar(src[i])) ++i;
            tokens.push_back(Token{TokKind::Ident, start, i - start});
            continue;
        }

        // Numeric literal: hex, float, or bare integer.
        if (IsDigitChar(c) || (c == '.' && i + 1 < n && IsDigitChar(src[i + 1]))) {
            size_t start = i;
            if (c == '0' && i + 1 < n && (src[i + 1] == 'x' || src[i + 1] == 'X')) {
                i += 2;
                while (i < n && IsHexDigitChar(src[i])) ++i;
                if (i < n && (src[i] == 'u' || src[i] == 'U')) ++i;
                tokens.push_back(Token{TokKind::HexLit, start, i - start});
                continue;
            }
            bool is_float = false;
            if (c == '.') {
                is_float = true;
                ++i;
                while (i < n && IsDigitChar(src[i])) ++i;
            } else {
                while (i < n && IsDigitChar(src[i])) ++i;
                if (i < n && src[i] == '.') {
                    is_float = true;
                    ++i;
                    while (i < n && IsDigitChar(src[i])) ++i;
                }
            }
            if (i < n && (src[i] == 'e' || src[i] == 'E')) {
                size_t saved = i;
                ++i;
                if (i < n && (src[i] == '+' || src[i] == '-')) ++i;
                if (i < n && IsDigitChar(src[i])) {
                    is_float = true;
                    while (i < n && IsDigitChar(src[i])) ++i;
                } else {
                    i = saved;
                }
            }
            bool has_u_suffix = false;
            if (i < n && (src[i] == 'f' || src[i] == 'F')) {
                is_float = true;
                ++i;
            } else if (i < n && (src[i] == 'u' || src[i] == 'U')) {
                has_u_suffix = true;
                ++i;
            }
            TokKind kind = is_float
                ? TokKind::FloatLit
                : (has_u_suffix ? TokKind::HexLit : TokKind::IntLit);
            tokens.push_back(Token{kind, start, i - start});
            continue;
        }

        // Multi-character operators we care about (for clean binary-op checking).
        if (i + 2 < n && ((c == '<' && src[i + 1] == '<') || (c == '>' && src[i + 1] == '>')) &&
            src[i + 2] == '=') {
            tokens.push_back(Token{TokKind::Symbol, i, 3});
            i += 3;
            continue;
        }
        if (i + 1 < n) {
            char c2 = src[i + 1];
            if ((c == '+' || c == '-' || c == '*' || c == '/' || c == '%' || c == '=' ||
                 c == '!' || c == '<' || c == '>' || c == '&' || c == '|' || c == '^') &&
                c2 == '=') {
                tokens.push_back(Token{TokKind::Symbol, i, 2});
                i += 2;
                continue;
            }
            if ((c == '&' && c2 == '&') || (c == '|' && c2 == '|') ||
                (c == '^' && c2 == '^') || (c == '+' && c2 == '+') ||
                (c == '-' && c2 == '-') || (c == '<' && c2 == '<') ||
                (c == '>' && c2 == '>')) {
                tokens.push_back(Token{TokKind::Symbol, i, 2});
                i += 2;
                continue;
            }
        }

        tokens.push_back(Token{TokKind::Symbol, i, 1});
        ++i;
    }

    return tokens;
}

std::string NormalizeTokensForMobileGlslEs(const std::string& src) {
    static const std::unordered_set<std::string_view> kFloatCalls = {
        "vec2", "vec3", "vec4", "mat2", "mat3", "mat4",
        "CAST2", "CAST3", "CAST4",
        "mix", "min", "max", "clamp", "pow", "step", "smoothstep", "mod",
        "abs", "sign", "floor", "trunc", "round", "ceil", "fract", "frac", "saturate",
        "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "sinh", "cosh", "tanh",
        "exp", "exp2", "log", "log2", "sqrt", "inversesqrt", "lerp", "dot", "cross",
        "length", "distance", "normalize", "reflect", "refract",
    };
    static const std::unordered_set<std::string_view> kIntegerOverloads = {
        "mix", "min", "max", "clamp", "abs", "sign",
    };
    static const std::unordered_set<std::string_view> kFloatingTypes = {
        "float", "vec2", "vec3", "vec4", "mat2", "mat3", "mat4",
        "mat2x2", "mat2x3", "mat2x4", "mat3x2", "mat3x3", "mat3x4",
        "mat4x2", "mat4x3", "mat4x4",
    };
    static const std::unordered_set<std::string_view> kIntTypes = {
        "int", "uint", "bool", "ivec2", "ivec3", "ivec4",
        "uvec2", "uvec3", "uvec4", "bvec2", "bvec3", "bvec4",
    };
    static const std::unordered_set<std::string_view> kFloatSamplerTypes = {
        "sampler2D", "sampler3D", "samplerCube", "sampler2DArray",
        "sampler2DShadow", "samplerCubeShadow", "sampler2DArrayShadow",
        "samplerExternalOES",
    };
    static const std::unordered_set<std::string_view> kIntSamplerTypes = {
        "isampler2D", "isampler3D", "isamplerCube", "isampler2DArray",
        "usampler2D", "usampler3D", "usamplerCube", "usampler2DArray",
    };

    auto tokens = TokenizeShader(src);
    auto tok_sv = [&](size_t idx) -> std::string_view {
        return std::string_view(src).substr(tokens[idx].start, tokens[idx].length);
    };

    std::vector<size_t> code;
    code.reserve(tokens.size());
    for (size_t i = 0; i < tokens.size(); ++i) {
        if (tokens[i].kind != TokKind::Comment && tokens[i].kind != TokKind::Directive) {
            code.push_back(i);
        }
    }

    // Precompute matching parenthesis and bracket indices for O(1) expression bounds lookup.
    std::vector<size_t> match_paren(code.size(), std::string::npos);
    std::vector<size_t> match_bracket(code.size(), std::string::npos);
    {
        std::vector<size_t> pstack;
        std::vector<size_t> bstack;
        for (size_t pos = 0; pos < code.size(); ++pos) {
            std::string_view t = tok_sv(code[pos]);
            if (t == "(") {
                pstack.push_back(pos);
            } else if (t == ")" && !pstack.empty()) {
                size_t open = pstack.back();
                pstack.pop_back();
                match_paren[open] = pos;
                match_paren[pos] = open;
            } else if (t == "[") {
                bstack.push_back(pos);
            } else if (t == "]" && !bstack.empty()) {
                size_t open = bstack.back();
                bstack.pop_back();
                match_bracket[open] = pos;
                match_bracket[pos] = open;
            }
        }
    }

    // Collect struct type names, variable declarations, and user-defined function signatures.
    std::unordered_set<std::string_view> struct_types;
    for (size_t pos = 0; pos + 1 < code.size(); ++pos) {
        if (tok_sv(code[pos]) == "struct" && tokens[code[pos + 1]].kind == TokKind::Ident) {
            struct_types.insert(tok_sv(code[pos + 1]));
        }
    }

    std::unordered_map<std::string_view, std::unordered_set<std::string_view>> declared_types;
    std::unordered_map<std::string_view, std::unordered_set<std::string_view>> user_fn_return_types;
    std::unordered_map<std::string_view, std::unordered_map<size_t, std::vector<bool>>>
        user_fn_float_params;
    static const std::unordered_set<std::string_view> kBuiltInFloatVars = {
        "gl_FragColor", "gl_FragData", "gl_Position", "gl_FragCoord", "gl_PointCoord",
        "M_PI", "g_Time", "g_Daytime", "g_Texture0Resolution", "g_Texture1Resolution",
        "g_Texture2Resolution", "g_Texture3Resolution", "g_Screen", "g_PointerPosition",
        "g_PointerPositionLast", "g_PointerState", "g_ParallaxPosition",
        "g_EffectTextureProjectionMatrix", "g_EffectTextureProjectionMatrixInverse",
        "g_ModelViewProjectionMatrix", "g_ModelViewProjectionMatrixInverse",
        "g_TextureReductionScale",
    };

    auto is_float_swizzle = [](std::string_view sw) -> bool {
        if (sw.empty() || sw.size() > 4) return false;
        for (char c : sw) {
            if (c != 'x' && c != 'y' && c != 'z' && c != 'w' &&
                c != 'r' && c != 'g' && c != 'b' && c != 'a' &&
                c != 's' && c != 't' && c != 'p' && c != 'q') {
                return false;
            }
        }
        return true;
    };

    auto is_decl_separator_keyword = [&](std::string_view id) -> bool {
        return kFloatingTypes.contains(id) || kIntTypes.contains(id) ||
               kFloatSamplerTypes.contains(id) || kIntSamplerTypes.contains(id) ||
               struct_types.contains(id) ||
               id == "in" || id == "out" || id == "inout" || id == "const" || id == "uniform" ||
               id == "highp" || id == "mediump" || id == "lowp" || id == "flat" ||
               id == "smooth" || id == "noperspective" || id == "centroid" ||
               id == "invariant" || id == "precise" || id == "layout" ||
               id == "coherent" || id == "volatile" || id == "restrict" ||
               id == "readonly" || id == "writeonly" || id == "buffer" || id == "shared";
    };

    auto record_post_brace_declarators = [&](size_t start_pos, std::string_view type_tag) -> size_t {
        size_t sscan = start_pos;
        int pdepth = 0;
        int bdepth = 0;
        bool after_eq = false;
        while (sscan < code.size() && tok_sv(code[sscan]) != ";") {
            std::string_view sst = tok_sv(code[sscan]);
            if (sst == "(") {
                ++pdepth;
            } else if (sst == ")") {
                if (pdepth > 0) --pdepth;
            } else if (sst == "[") {
                ++bdepth;
            } else if (sst == "]") {
                if (bdepth > 0) --bdepth;
            } else if (pdepth == 0 && bdepth == 0) {
                if (sst == "=") {
                    after_eq = true;
                } else if (sst == ",") {
                    after_eq = false;
                } else if (!after_eq && tokens[code[sscan]].kind == TokKind::Ident) {
                    declared_types[sst].insert(type_tag);
                }
            }
            ++sscan;
        }
        return sscan;
    };

    for (size_t pos = 0; pos + 1 < code.size(); ++pos) {
        std::string_view t = tok_sv(code[pos]);
        if (t == "struct") {
            // Skip struct member declarations so field names do not pollute local variable types.
            size_t sscan = pos + 1;
            std::string_view struct_name;
            if (tokens[code[sscan]].kind == TokKind::Ident) {
                struct_name = tok_sv(code[sscan]);
                ++sscan;
            }
            if (sscan < code.size() && tok_sv(code[sscan]) == "{") {
                int sdepth = 1;
                ++sscan;
                while (sscan < code.size() && sdepth > 0) {
                    std::string_view sst = tok_sv(code[sscan]);
                    if (sst == "{") ++sdepth;
                    else if (sst == "}") --sdepth;
                    ++sscan;
                }
                std::string_view tag = struct_name.empty() ? std::string_view("<struct>") : struct_name;
                sscan = record_post_brace_declarators(sscan, tag);
                pos = (sscan > 0) ? (sscan - 1) : pos;
            }
            continue;
        }
        // GLSL ES 3.00 Interface Blocks: `uniform BlockName { ... } instanceName;`
        // When an instance name is present, skip the block body so member names do not pollute
        // local variable types, and record the instance name as a non-float `<block>`.
        // Anonymous blocks (`uniform BlockName { ... };`) expose their members in global scope.
        if ((t == "uniform" || t == "in" || t == "out" || t == "buffer") &&
            pos + 2 < code.size() &&
            tokens[code[pos + 1]].kind == TokKind::Ident &&
            tok_sv(code[pos + 2]) == "{") {
            size_t sscan = pos + 3;
            int sdepth = 1;
            while (sscan < code.size() && sdepth > 0) {
                std::string_view sst = tok_sv(code[sscan]);
                if (sst == "{") ++sdepth;
                else if (sst == "}") --sdepth;
                ++sscan;
            }
            if (sdepth == 0 && sscan < code.size() && tok_sv(code[sscan]) != ";") {
                sscan = record_post_brace_declarators(sscan, "<block>");
                pos = (sscan > 0) ? (sscan - 1) : pos;
                continue;
            }
            continue;
        }

        bool is_value_type =
            kFloatingTypes.contains(t) || kIntTypes.contains(t) ||
            kFloatSamplerTypes.contains(t) || kIntSamplerTypes.contains(t) ||
            struct_types.contains(t);
        if (!is_value_type && t != "void") continue;

        // Support GLSL ES 3.00 type-bracket array declarations (`int[2] arr;`, `float[2] f();`).
        size_t id_pos = pos + 1;
        while (id_pos < code.size() && tok_sv(code[id_pos]) == "[" &&
               match_bracket[id_pos] != std::string::npos) {
            id_pos = match_bracket[id_pos] + 1;
        }
        if (id_pos >= code.size() || tokens[code[id_pos]].kind != TokKind::Ident) continue;
        std::string_view ident = tok_sv(code[id_pos]);

        // Function definition/prototype: `<retType> [dims] <fnName> ( <params> )`
        if (id_pos + 1 < code.size() && tok_sv(code[id_pos + 1]) == "(") {
            user_fn_return_types[ident].insert(t);
            int pdepth = 1;
            size_t k = id_pos + 2;
            std::vector<bool> param_is_float;
            bool cur_float = false;
            bool cur_is_array = false;
            bool has_param_tokens = false;
            size_t param_token_count = 0;
            std::string_view first_param_tok;
            while (k < code.size() && pdepth > 0) {
                std::string_view kt = tok_sv(code[k]);
                if (kt == "(") {
                    ++pdepth;
                } else if (kt == ")") {
                    --pdepth;
                    if (pdepth == 0) {
                        if (has_param_tokens &&
                            !(param_token_count == 1 && first_param_tok == "void")) {
                            param_is_float.push_back(cur_float && !cur_is_array);
                        }
                        break;
                    }
                } else if (kt == "," && pdepth == 1) {
                    param_is_float.push_back(cur_float && !cur_is_array);
                    cur_float = false;
                    cur_is_array = false;
                    has_param_tokens = false;
                    param_token_count = 0;
                    first_param_tok = {};
                } else if (pdepth == 1) {
                    if (!has_param_tokens) first_param_tok = kt;
                    has_param_tokens = true;
                    ++param_token_count;
                    if (kt == "[") {
                        cur_is_array = true;
                    } else if (kFloatingTypes.contains(kt)) {
                        cur_float = true;
                    } else if (kIntTypes.contains(kt) || kFloatSamplerTypes.contains(kt) ||
                               kIntSamplerTypes.contains(kt) || struct_types.contains(kt)) {
                        cur_float = false;
                    }
                }
                ++k;
            }
            size_t arity = param_is_float.size();
            auto& overloads = user_fn_float_params[ident];
            auto ov_it = overloads.find(arity);
            if (ov_it == overloads.end()) {
                overloads[arity] = std::move(param_is_float);
            } else {
                for (size_t pi = 0; pi < arity; ++pi) {
                    ov_it->second[pi] = ov_it->second[pi] && param_is_float[pi];
                }
            }
            continue;
        }

        if (!is_value_type) continue;

        // Variable or parameter declaration (handles `float a, b = 1;` and `int[2] a, b;` too).
        declared_types[ident].insert(t);
        size_t scan = id_pos + 1;
        int pdepth = 0;
        int bdepth = 0;
        while (scan < code.size()) {
            std::string_view st = tok_sv(code[scan]);
            if (st == "(") {
                ++pdepth;
            } else if (st == ")") {
                if (pdepth == 0) break; // end of parameter list
                --pdepth;
            } else if (st == "[") {
                ++bdepth;
            } else if (st == "]") {
                if (bdepth > 0) --bdepth;
            } else if (st == ";" || st == "{" || st == "}") {
                break;
            } else if (st == "," && pdepth == 0 && bdepth == 0) {
                // Multi-variable declaration only if next token is a non-keyword identifier.
                if (scan + 1 < code.size() && tokens[code[scan + 1]].kind == TokKind::Ident) {
                    std::string_view next_id = tok_sv(code[scan + 1]);
                    if (!is_decl_separator_keyword(next_id)) {
                        declared_types[next_id].insert(t);
                    } else {
                        break;
                    }
                }
            }
            ++scan;
        }
    }

    // Map from token index to replacement text.
    std::map<size_t, std::string> replacements;

    auto is_float_var = [&](std::string_view name) -> bool {
        auto it = declared_types.find(name);
        if (it != declared_types.end() && !it->second.empty()) {
            for (auto decl_t : it->second) {
                if (!kFloatingTypes.contains(decl_t)) return false;
            }
            return true;
        }
        return kBuiltInFloatVars.contains(name);
    };

    auto is_int_vec_var = [&](std::string_view name) -> bool {
        auto it = declared_types.find(name);
        if (it == declared_types.end() || it->second.empty()) return false;
        for (auto decl_t : it->second) {
            if (kIntTypes.contains(decl_t) && decl_t != "int" && decl_t != "uint") {
                return true;
            }
        }
        return false;
    };

    auto is_user_float_fn = [&](std::string_view name) -> bool {
        auto it = user_fn_return_types.find(name);
        if (it == user_fn_return_types.end() || it->second.empty()) return false;
        for (auto ret_t : it->second) {
            if (!kFloatingTypes.contains(ret_t)) return false;
        }
        return true;
    };

    auto is_float_lit_or_promoted = [&](size_t ti) -> bool {
        if (tokens[ti].kind == TokKind::FloatLit) return true;
        auto it = replacements.find(ti);
        return it != replacements.end() && it->second.find('.') != std::string::npos;
    };

    auto is_builtin_we_float_sampler = [](std::string_view name) -> bool {
        if (!name.starts_with("g_Texture") || name.size() <= 9) return false;
        for (size_t i = 9; i < name.size(); ++i) {
            if (!IsDigitChar(name[i])) return false;
        }
        return true;
    };

    auto is_float_sampler_var = [&](std::string_view name) -> bool {
        auto it = declared_types.find(name);
        if (it != declared_types.end() && !it->second.empty()) {
            for (auto decl_t : it->second) {
                if (!kFloatSamplerTypes.contains(decl_t)) return false;
            }
            return true;
        }
        return is_builtin_we_float_sampler(name);
    };

    auto is_non_float_sampler_var = [&](std::string_view name) -> bool {
        auto it = declared_types.find(name);
        if (it == declared_types.end() || it->second.empty()) return false;
        for (auto decl_t : it->second) {
            if (!kFloatSamplerTypes.contains(decl_t)) return true;
        }
        return false;
    };

    auto is_non_call_keyword = [](std::string_view sv) -> bool {
        return sv == "return" || sv == "if" || sv == "while" || sv == "for" ||
               sv == "switch" || sv == "case" || sv == "else";
    };

    auto is_legacy_float_tex_fn = [](std::string_view fn) -> bool {
        return fn == "texSample2D" || fn == "texture2D";
    };

    auto is_generic_es3_tex_fn = [](std::string_view fn) -> bool {
        return fn == "texture" || fn == "textureLod" || fn == "textureProj";
    };

    auto op_precedence = [](std::string_view op) -> int {
        if (op == "*" || op == "/" || op == "%") return 8;
        if (op == "+" || op == "-") return 7;
        if (op == "<<" || op == ">>") return 6;
        if (op == "<" || op == ">" || op == "<=" || op == ">=") return 5;
        if (op == "==" || op == "!=") return 4;
        if (op == "&" || op == "^" || op == "|") return 3;
        if (op == "&&" || op == "^^" || op == "||") return 2;
        if (op == "=" || op == "+=" || op == "-=" || op == "*=" || op == "/=" ||
            op == "%=" || op == "<<=" || op == ">>=" || op == "&=" || op == "^=" ||
            op == "|=") {
            return 1;
        }
        return 0;
    };

    auto is_arith_op = [](std::string_view op) -> bool {
        return op == "+" || op == "-" || op == "*" || op == "/" ||
               op == "+=" || op == "-=" || op == "*=" || op == "/=" ||
               op == "<" || op == ">" || op == "<=" || op == ">=" ||
               op == "==" || op == "!=";
    };

    // Strict positive expression-type probe: never relies on LHS context or `!is_int_var`.
    // Expressions whose type cannot be positively proven to be floating-point return false.
    struct TypeProbe {
        const std::vector<Token>& tokens;
        const std::vector<size_t>& code;
        const std::vector<size_t>& match_paren;
        const std::vector<size_t>& match_bracket;
        const std::map<size_t, std::string>& replacements;
        const std::string& src;
        const std::unordered_map<std::string_view, std::unordered_set<std::string_view>>&
            user_fn_returns;
        const decltype(is_float_var)& fn_is_float_var;
        const decltype(is_user_float_fn)& fn_is_user_float_fn;
        const decltype(is_float_lit_or_promoted)& fn_is_float_lit;
        const decltype(is_float_swizzle)& fn_is_float_swizzle;
        const decltype(is_non_call_keyword)& fn_is_non_call_kw;
        const decltype(is_legacy_float_tex_fn)& fn_is_legacy_tex;
        const decltype(is_generic_es3_tex_fn)& fn_is_generic_tex;
        const decltype(is_float_sampler_var)& fn_is_float_sampler;
        const decltype(is_non_float_sampler_var)& fn_is_non_float_sampler;

        std::string_view sv(size_t code_idx) const {
            const Token& tk = tokens[code[code_idx]];
            return std::string_view(src).substr(tk.start, tk.length);
        }

        // Extracts the base identifier of the first argument of a sampler call (e.g. `tex` from
        // `texture(tex, uv)` or `texture(texArr[i], uv)`). Returns empty if complex/member access.
        std::string_view first_arg_base_ident(size_t open_p, size_t end_pos) const {
            int pdep = 0;
            int bdep = 0;
            size_t lo = open_p + 1;
            size_t hi = end_pos;
            for (size_t k = open_p + 1; k < end_pos; ++k) {
                std::string_view kt = sv(k);
                if (kt == "(") ++pdep;
                else if (kt == ")" && pdep > 0) --pdep;
                else if (kt == "[") ++bdep;
                else if (kt == "]" && bdep > 0) --bdep;
                else if (kt == "," && pdep == 0 && bdep == 0) {
                    hi = k;
                    break;
                }
            }
            while (lo + 1 < hi && sv(lo) == "(" && match_paren[lo] == hi - 1) {
                ++lo;
                --hi;
            }
            while (hi > lo && sv(hi - 1) == "]" &&
                   match_bracket[hi - 1] != std::string::npos &&
                   match_bracket[hi - 1] >= lo) {
                hi = match_bracket[hi - 1];
            }
            if (hi == lo + 1 && tokens[code[lo]].kind == TokKind::Ident) {
                return sv(lo);
            }
            return {};
        }

        bool ending_at_is_float(size_t end_pos, int depth) const {
            if (depth > 16 || end_pos >= code.size()) return false;
            size_t ti = code[end_pos];
            std::string_view tok = sv(end_pos);

            // Postfix increment/decrement (`x++`, `x--`).
            if (tok == "++" || tok == "--") {
                return end_pos > 0 && ending_at_is_float(end_pos - 1, depth + 1);
            }
            // Check member/swizzle access BEFORE standalone variable lookup so `coords[0].x`
            // never resolves `.x` against an unrelated variable named `x`.
            if (end_pos >= 2 && sv(end_pos - 1) == ".") {
                return fn_is_float_swizzle(tok) && ending_at_is_float(end_pos - 2, depth + 1);
            }
            if (fn_is_float_lit(ti)) return true;
            if (tokens[ti].kind == TokKind::Ident) {
                return fn_is_float_var(tok);
            }
            if (tok == "]" && match_bracket[end_pos] != std::string::npos) {
                size_t open_b = match_bracket[end_pos];
                return open_b > 0 && ending_at_is_float(open_b - 1, depth + 1);
            }
            if (tok == ")" && match_paren[end_pos] != std::string::npos) {
                size_t open_p = match_paren[end_pos];
                if (open_p > 0 && tokens[code[open_p - 1]].kind == TokKind::Ident &&
                    !fn_is_non_call_kw(sv(open_p - 1))) {
                    // Member method calls such as `arr.length()` / `v.length()` return int,
                    // never a free float builtin function.
                    if (open_p >= 2 && sv(open_p - 2) == ".") {
                        return false;
                    }
                    std::string_view fn = sv(open_p - 1);
                    if (auto rep_it = replacements.find(code[open_p - 1]);
                        rep_it != replacements.end() &&
                        (rep_it->second.starts_with("float(") ||
                         rep_it->second.starts_with("vec"))) {
                        return true;
                    }
                    if (kIntTypes.contains(fn)) return false;
                    if (kFloatingTypes.contains(fn) ||
                        fn == "CAST2" || fn == "CAST3" || fn == "CAST4") {
                        return true;
                    }
                    // User-defined functions shadow HLSL compatibility names (`saturate`, `frac`,
                    // `lerp`, `atan2`), so check them before built-in float call lists.
                    if (user_fn_returns.contains(fn)) {
                        return fn_is_user_float_fn(fn);
                    }
                    if (fn_is_legacy_tex(fn)) {
                        std::string_view sampler_id = first_arg_base_ident(open_p, end_pos);
                        if (!sampler_id.empty() && fn_is_non_float_sampler(sampler_id)) {
                            return false;
                        }
                        return true;
                    }
                    if (fn_is_generic_tex(fn)) {
                        // GLSL ES 3.00 `texture`/`textureLod`/`textureProj` return `ivec4`/`uvec4`
                        // for `isampler*`/`usampler*`; require positive proof of a float sampler.
                        std::string_view sampler_id = first_arg_base_ident(open_p, end_pos);
                        return !sampler_id.empty() && fn_is_float_sampler(sampler_id);
                    }
                    if (kFloatCalls.contains(fn) && !kIntegerOverloads.contains(fn)) return true;
                    if (kIntegerOverloads.contains(fn)) {
                        int pdep = 1;
                        int bdep = 0;
                        size_t arg_lo = open_p + 1;
                        for (size_t k = open_p + 1; k <= end_pos; ++k) {
                            std::string_view kt = sv(k);
                            if (kt == "(") ++pdep;
                            else if (kt == "[") ++bdep;
                            else if (kt == "]") --bdep;
                            if ((kt == "," && pdep == 1 && bdep == 0) || k == end_pos) {
                                if (span_is_float(arg_lo, k, depth + 1)) return true;
                                arg_lo = k + 1;
                            }
                            if (kt == ")") --pdep;
                        }
                        return false;
                    }
                    return false;
                }
                return span_is_float(open_p + 1, end_pos, depth + 1);
            }
            return false;
        }

        bool starting_at_is_float(size_t start_pos, int depth) const {
            if (depth > 16 || start_pos >= code.size()) return false;
            size_t p = start_pos;
            while (p + 1 < code.size() &&
                   (sv(p) == "+" || sv(p) == "-" || sv(p) == "++" || sv(p) == "--")) {
                ++p;
            }
            size_t ti = code[p];
            std::string_view tok = sv(p);
            if (tok == "(" && match_paren[p] != std::string::npos) {
                p = match_paren[p];
            } else if (tokens[ti].kind == TokKind::Ident && !fn_is_non_call_kw(tok) &&
                       p + 1 < code.size() && sv(p + 1) == "(" &&
                       match_paren[p + 1] != std::string::npos) {
                p = match_paren[p + 1];
            } else if (tokens[ti].kind != TokKind::Ident &&
                       tokens[ti].kind != TokKind::FloatLit &&
                       tokens[ti].kind != TokKind::IntLit &&
                       tokens[ti].kind != TokKind::HexLit) {
                return false;
            }
            while (p + 1 < code.size()) {
                if (sv(p + 1) == "[" && match_bracket[p + 1] != std::string::npos) {
                    p = match_bracket[p + 1];
                } else if (sv(p + 1) == "." && p + 2 < code.size() &&
                           tokens[code[p + 2]].kind == TokKind::Ident) {
                    p += 2;
                    if (p + 1 < code.size() && sv(p + 1) == "(" &&
                        match_paren[p + 1] != std::string::npos) {
                        p = match_paren[p + 1];
                    }
                } else if (sv(p + 1) == "++" || sv(p + 1) == "--") {
                    ++p;
                } else {
                    break;
                }
            }
            return ending_at_is_float(p, depth + 1);
        }

        bool span_is_float(size_t lo, size_t hi, int depth) const {
            if (lo >= hi || depth > 16) return false;
            int pdep = 0;
            int bdep = 0;
            int qdep = 0;
            size_t last_comma = std::string::npos;
            size_t q_pos = std::string::npos;
            size_t c_pos = std::string::npos;
            bool has_bool_op = false;
            for (size_t k = lo; k < hi; ++k) {
                std::string_view kt = sv(k);
                if (kt == "(") ++pdep;
                else if (kt == ")" && pdep > 0) --pdep;
                else if (kt == "[") ++bdep;
                else if (kt == "]" && bdep > 0) --bdep;
                else if (pdep == 0 && bdep == 0) {
                    if (kt == "," && qdep == 0) {
                        last_comma = k;
                    } else if (kt == "?") {
                        if (qdep == 0 && q_pos == std::string::npos) {
                            q_pos = k;
                        }
                        ++qdep;
                    } else if (kt == ":") {
                        if (qdep > 0) {
                            --qdep;
                            if (qdep == 0 && q_pos != std::string::npos &&
                                c_pos == std::string::npos) {
                                c_pos = k;
                            }
                        }
                    } else if (kt == "==" || kt == "!=" || kt == "<" || kt == "<=" ||
                               kt == ">" || kt == ">=" || kt == "&&" || kt == "||" ||
                               kt == "^^") {
                        has_bool_op = true;
                    }
                }
            }
            if (last_comma != std::string::npos) {
                return span_is_float(last_comma + 1, hi, depth + 1);
            }
            if (q_pos != std::string::npos && c_pos != std::string::npos) {
                return span_is_float(q_pos + 1, c_pos, depth + 1) ||
                       span_is_float(c_pos + 1, hi, depth + 1);
            }
            if (has_bool_op) return false;

            size_t p = lo;
            while (p < hi) {
                std::string_view kt = sv(p);
                size_t ti = code[p];
                if (kt == "(" && match_paren[p] != std::string::npos && match_paren[p] < hi) {
                    p = match_paren[p];
                } else if (tokens[ti].kind == TokKind::Ident && !fn_is_non_call_kw(kt) &&
                           p + 1 < hi && sv(p + 1) == "(" &&
                           match_paren[p + 1] != std::string::npos && match_paren[p + 1] < hi) {
                    p = match_paren[p + 1];
                } else if (tokens[ti].kind != TokKind::Ident &&
                           tokens[ti].kind != TokKind::FloatLit &&
                           tokens[ti].kind != TokKind::IntLit &&
                           tokens[ti].kind != TokKind::HexLit) {
                    ++p;
                    continue;
                }
                while (p + 1 < hi) {
                    if (sv(p + 1) == "[" && match_bracket[p + 1] != std::string::npos &&
                        match_bracket[p + 1] < hi) {
                        p = match_bracket[p + 1];
                    } else if (sv(p + 1) == "." && p + 2 < hi &&
                               tokens[code[p + 2]].kind == TokKind::Ident) {
                        p += 2;
                        if (p + 1 < hi && sv(p + 1) == "(" &&
                            match_paren[p + 1] != std::string::npos && match_paren[p + 1] < hi) {
                            p = match_paren[p + 1];
                        }
                    } else if (sv(p + 1) == "++" || sv(p + 1) == "--") {
                        ++p;
                    } else {
                        break;
                    }
                }
                if (ending_at_is_float(p, depth + 1)) return true;
                ++p;
            }
            return false;
        }
    };

    TypeProbe probe{
        tokens,
        code,
        match_paren,
        match_bracket,
        replacements,
        src,
        user_fn_return_types,
        is_float_var,
        is_user_float_fn,
        is_float_lit_or_promoted,
        is_float_swizzle,
        is_non_call_keyword,
        is_legacy_float_tex_fn,
        is_generic_es3_tex_fn,
        is_float_sampler_var,
        is_non_float_sampler_var,
    };

    auto has_floating_type = [&](const std::vector<size_t>& arg_positions) -> bool {
        if (arg_positions.empty()) return false;
        return probe.span_is_float(arg_positions.front(), arg_positions.back() + 1, 0);
    };

    // 1. Rename GLSL ES reserved keyword `sample` -> `_sample`.
    for (size_t ti : code) {
        if (tokens[ti].kind == TokKind::Ident && tok_sv(ti) == "sample") {
            replacements[ti] = "_sample";
        }
    }

    // 2. Track tokens inside `[...]` subscripts, `for (...)` headers, and integer casts.
    std::vector<bool> inside_brackets(code.size(), false);
    std::vector<bool> inside_for_header(code.size(), false);
    std::vector<bool> inside_int_cast(code.size(), false);
    {
        int bdepth = 0;
        for (size_t pos = 0; pos < code.size(); ++pos) {
            std::string_view t = tok_sv(code[pos]);
            if (t == "[") {
                ++bdepth;
                inside_brackets[pos] = true;
            } else if (t == "]") {
                inside_brackets[pos] = true;
                if (bdepth > 0) --bdepth;
            } else if (bdepth > 0) {
                inside_brackets[pos] = true;
            }
        }
        for (size_t pos = 0; pos + 1 < code.size(); ++pos) {
            if (tok_sv(code[pos]) == "for" && tok_sv(code[pos + 1]) == "(") {
                size_t close = match_paren[pos + 1];
                if (close != std::string::npos) {
                    for (size_t k = pos + 1; k <= close; ++k) inside_for_header[k] = true;
                }
            } else if (kIntTypes.contains(tok_sv(code[pos])) && tok_sv(code[pos + 1]) == "(") {
                size_t close = match_paren[pos + 1];
                if (close != std::string::npos) {
                    for (size_t k = pos + 1; k <= close; ++k) inside_int_cast[k] = true;
                }
            }
        }
    }

    auto promote_lit = [&](size_t ti) -> bool {
        if (tokens[ti].kind != TokKind::IntLit) return false;
        if (replacements.contains(ti)) return false;
        std::string_view lit = tok_sv(ti);
        // Preserve non-zero octal integer literals (`010` == 8) rather than changing value to 10.0.
        if (lit.size() > 1 && lit[0] == '0') {
            bool all_zero = true;
            for (char c : lit) {
                if (c != '0') {
                    all_zero = false;
                    break;
                }
            }
            if (!all_zero) return false;
            replacements[ti] = "0.0";
            return true;
        }
        replacements[ti] = std::string(lit) + ".0";
        return true;
    };

    // Promote bare integer literals directly inside a float-valued sub-expression `code[lo..hi)`
    // (skipping subscripts, int casts, and integer variables).
    auto promote_arg_if_scalar = [&](const std::vector<size_t>& arg_positions) -> bool {
        size_t lit_pos = std::string::npos;
        if (arg_positions.size() == 1) {
            lit_pos = arg_positions[0];
        } else if (arg_positions.size() == 2 &&
                   (tok_sv(code[arg_positions[0]]) == "+" ||
                    tok_sv(code[arg_positions[0]]) == "-")) {
            lit_pos = arg_positions[1];
        }
        if (lit_pos != std::string::npos &&
            !inside_brackets[lit_pos] &&
            !inside_int_cast[lit_pos]) {
            return promote_lit(code[lit_pos]);
        }
        return false;
    };

    // Fixed-point passes (converges in 1-3 iterations) so chained float expressions like
    // `min(1, 1 - sqrt(1 - pow(v, 2)))` and `pointer * 2 - 1` propagate cleanly.
    for (int round = 0; round < 4; ++round) {
        bool changed_this_round = false;

        // 3. Builtin & user-defined float function calls.
        for (size_t pos = 0; pos + 1 < code.size(); ++pos) {
            std::string_view fn = tok_sv(code[pos]);
            if (tok_sv(code[pos + 1]) != "(") continue;
            if (pos > 0 && tok_sv(code[pos - 1]) == ".") continue;
            bool is_builtin_float = kFloatCalls.contains(fn);
            bool is_user_fn = user_fn_return_types.contains(fn);
            if (!is_builtin_float && !is_user_fn) continue;
            // Skip function declarations/definitions (`<type> [dims] fn(...)`).
            if (pos > 0) {
                size_t type_pos = pos - 1;
                while (tok_sv(code[type_pos]) == "]" &&
                       match_bracket[type_pos] != std::string::npos &&
                       match_bracket[type_pos] > 0) {
                    type_pos = match_bracket[type_pos] - 1;
                }
                std::string_view prev_t = tok_sv(code[type_pos]);
                if (kFloatingTypes.contains(prev_t) || kIntTypes.contains(prev_t) ||
                    struct_types.contains(prev_t) || prev_t == "void") {
                    continue;
                }
            }
            size_t close = match_paren[pos + 1];
            if (close == std::string::npos) continue;

            std::vector<std::vector<size_t>> args;
            {
                int depth = 1;
                int brackets = 0;
                size_t arg_start = pos + 2;
                for (size_t k = pos + 2; k <= close; ++k) {
                    std::string_view t = tok_sv(code[k]);
                    if (t == "(") ++depth;
                    else if (t == "[") ++brackets;
                    else if (t == "]") --brackets;
                    if ((t == "," && depth == 1 && brackets == 0) || (k == close)) {
                        if (!(k == close && arg_start == k && args.empty())) {
                            std::vector<size_t> arg;
                            for (size_t a = arg_start; a < k; ++a) arg.push_back(a);
                            args.push_back(std::move(arg));
                        }
                        arg_start = k + 1;
                    }
                    if (t == ")") --depth;
                }
            }

            if (is_user_fn) {
                auto ufn_it = user_fn_float_params.find(fn);
                if (ufn_it != user_fn_float_params.end()) {
                    auto ov_it = ufn_it->second.find(args.size());
                    if (ov_it != ufn_it->second.end()) {
                        const auto& mask = ov_it->second;
                        for (size_t ai = 0; ai < args.size(); ++ai) {
                            if (mask[ai] && promote_arg_if_scalar(args[ai])) {
                                changed_this_round = true;
                            }
                        }
                    }
                }
                continue;
            }

            if (kIntegerOverloads.contains(fn)) {
                bool any_float = false;
                for (const auto& a : args) {
                    if (has_floating_type(a)) {
                        any_float = true;
                        break;
                    }
                }
                if (!any_float) {
                    // Preserve integer overload arguments; only wrap the whole call with an
                    // explicit float cast when directly assigned to a float or directly combined
                    // with a positively-confirmed float operand (e.g. `g_Time / max(1, N - 2)`).
                    bool can_wrap_assign =
                        (pos >= 3 && tok_sv(code[pos - 1]) == "=" &&
                         kFloatingTypes.contains(tok_sv(code[pos - 3])) &&
                         close + 1 < code.size() &&
                         (tok_sv(code[close + 1]) == ";" || tok_sv(code[close + 1]) == ","));
                    bool adj_left_float =
                        (!inside_brackets[pos] && !inside_int_cast[pos] &&
                         pos >= 2 && is_arith_op(tok_sv(code[pos - 1])) &&
                         (close + 1 >= code.size() ||
                          op_precedence(tok_sv(code[close + 1])) <=
                              op_precedence(tok_sv(code[pos - 1]))) &&
                         probe.ending_at_is_float(pos - 2, 0));
                    bool adj_right_float =
                        (!inside_brackets[pos] && !inside_int_cast[pos] &&
                         close + 2 < code.size() && is_arith_op(tok_sv(code[close + 1])) &&
                         (pos == 0 ||
                          op_precedence(tok_sv(code[pos - 1])) <=
                              op_precedence(tok_sv(code[close + 1]))) &&
                         probe.starting_at_is_float(close + 2, 0));
                    bool has_int_vec_arg = false;
                    if (adj_left_float || adj_right_float) {
                        for (const auto& a : args) {
                            for (size_t p : a) {
                                std::string_view pt = tok_sv(code[p]);
                                if ((kIntTypes.contains(pt) && pt != "int" && pt != "uint") ||
                                    is_int_vec_var(pt)) {
                                    has_int_vec_arg = true;
                                    break;
                                }
                            }
                            if (has_int_vec_arg) break;
                        }
                    }
                    if (!replacements.contains(code[pos]) && !replacements.contains(code[close])) {
                        if (can_wrap_assign) {
                            std::string cast_call(tok_sv(code[pos - 3]));
                            cast_call += '(';
                            cast_call += fn;
                            replacements[code[pos]] = std::move(cast_call);
                            replacements[code[close]] = "))";
                            changed_this_round = true;
                        } else if ((adj_left_float || adj_right_float) && !has_int_vec_arg) {
                            std::string cast_call("float(");
                            cast_call += fn;
                            replacements[code[pos]] = std::move(cast_call);
                            replacements[code[close]] = "))";
                            changed_this_round = true;
                        }
                    }
                    continue;
                }
            }

            for (const auto& a : args) {
                if (promote_arg_if_scalar(a)) {
                    changed_this_round = true;
                }
            }
        }

        // 4. Float variable declarations & assignments (`float x = 1;`, `v_TexCoord.z = 0;`).
        auto is_float_assign_target = [&](size_t eq_pos) -> bool {
            if (eq_pos >= 2 && kFloatingTypes.contains(tok_sv(code[eq_pos - 2])) &&
                tokens[code[eq_pos - 1]].kind == TokKind::Ident) {
                return true;
            }
            return eq_pos >= 1 && probe.ending_at_is_float(eq_pos - 1, 0);
        };

        for (size_t pos = 0; pos + 2 < code.size(); ++pos) {
            if (inside_for_header[pos] || inside_brackets[pos] || inside_int_cast[pos]) continue;
            if (tok_sv(code[pos]) != "=" || !is_float_assign_target(pos)) continue;

            size_t sign_off = (pos + 1 < code.size() &&
                               (tok_sv(code[pos + 1]) == "+" || tok_sv(code[pos + 1]) == "-"))
                ? 1
                : 0;
            size_t lit_pos = pos + 1 + sign_off;
            if (lit_pos + 1 < code.size() &&
                tokens[code[lit_pos]].kind == TokKind::IntLit &&
                (tok_sv(code[lit_pos + 1]) == ";" || tok_sv(code[lit_pos + 1]) == ",")) {
                if (promote_lit(code[lit_pos])) changed_this_round = true;
            }
        }

        // 5. Floating binary expressions & ternary branches (`1e-5 + 2`, `floatVar * 2`,
        //    `2 * abs(x)`, `saturate(...) - 1`, `pointer * 2.0 - 1`, `cond ? 0.159 : 1`).
        auto is_unary_delimiter = [&](size_t idx) -> bool {
            std::string_view t = tok_sv(code[idx]);
            return is_arith_op(t) || t == "%" || t == "<<" || t == ">>" ||
                   t == "==" || t == "!=" || t == "&" || t == "^" || t == "|" ||
                   t == "&&" || t == "^^" || t == "||" || t == "=" ||
                   t == "%=" || t == "<<=" || t == ">>=" || t == "&=" || t == "^=" ||
                   t == "|=" || t == "(" || t == "[" || t == "," || t == "?" ||
                   t == ":" || t == ";" || t == "{" || t == "}" || t == "return";
        };

        auto find_ternary_question = [&](size_t colon_pos) -> size_t {
            int pdep = 0;
            int bdep = 0;
            int cdep = 0;
            for (size_t k = colon_pos; k > 0; --k) {
                std::string_view kt = tok_sv(code[k - 1]);
                if (kt == ")") ++pdep;
                else if (kt == "(") {
                    if (pdep == 0) return std::string::npos;
                    --pdep;
                } else if (kt == "]") ++bdep;
                else if (kt == "[") {
                    if (bdep == 0) return std::string::npos;
                    --bdep;
                } else if (pdep == 0 && bdep == 0) {
                    if (kt == ";" || kt == "{" || kt == "}" || kt == ",") {
                        return std::string::npos;
                    }
                    if (kt == ":") {
                        ++cdep;
                    } else if (kt == "?") {
                        if (cdep == 0) return k - 1;
                        --cdep;
                    }
                }
            }
            return std::string::npos;
        };

        auto find_ternary_branch_end = [&](size_t start_pos) -> size_t {
            int pdep = 0;
            int bdep = 0;
            int qdep = 0;
            for (size_t k = start_pos; k < code.size(); ++k) {
                std::string_view kt = tok_sv(code[k]);
                if (kt == "(") ++pdep;
                else if (kt == ")") {
                    if (pdep == 0) return k;
                    --pdep;
                } else if (kt == "[") ++bdep;
                else if (kt == "]") {
                    if (bdep == 0) return k;
                    --bdep;
                } else if (pdep == 0 && bdep == 0) {
                    if (kt == "?") {
                        ++qdep;
                    } else if (kt == ":") {
                        if (qdep == 0) return k;
                        --qdep;
                    } else if (kt == ";" || kt == "," || kt == "}") {
                        return k;
                    }
                }
            }
            return code.size();
        };

        for (size_t pos = 0; pos < code.size(); ++pos) {
            if (inside_brackets[pos] || inside_for_header[pos] || inside_int_cast[pos]) continue;
            size_t ti = code[pos];
            if (tokens[ti].kind != TokKind::IntLit || replacements.contains(ti)) continue;

            bool promote = false;
            int right_prec = (pos + 1 < code.size()) ? op_precedence(tok_sv(code[pos + 1])) : 0;
            int left_prec = (pos >= 1) ? op_precedence(tok_sv(code[pos - 1])) : 0;

            if (pos >= 2 && is_arith_op(tok_sv(code[pos - 1])) &&
                right_prec <= left_prec &&
                probe.ending_at_is_float(pos - 2, 0)) {
                promote = true;
            } else if (pos >= 3 &&
                       (tok_sv(code[pos - 1]) == "+" || tok_sv(code[pos - 1]) == "-") &&
                       is_arith_op(tok_sv(code[pos - 2])) &&
                       is_unary_delimiter(pos - 2) &&
                       right_prec <= op_precedence(tok_sv(code[pos - 2])) &&
                       probe.ending_at_is_float(pos - 3, 0)) {
                promote = true;
            } else if (pos + 2 < code.size() && is_arith_op(tok_sv(code[pos + 1])) &&
                       (left_prec <= op_precedence(tok_sv(code[pos + 1])) ||
                        (pos >= 2 &&
                         (tok_sv(code[pos - 1]) == "+" || tok_sv(code[pos - 1]) == "-") &&
                         is_unary_delimiter(pos - 2))) &&
                       probe.starting_at_is_float(pos + 2, 0)) {
                promote = true;
            } else if (pos >= 2 && tok_sv(code[pos - 1]) == ":" && right_prec == 0) {
                size_t q_pos = find_ternary_question(pos - 1);
                if (q_pos != std::string::npos &&
                    probe.span_is_float(q_pos + 1, pos - 1, 0)) {
                    promote = true;
                }
            } else if (pos >= 3 &&
                       (tok_sv(code[pos - 1]) == "+" || tok_sv(code[pos - 1]) == "-") &&
                       tok_sv(code[pos - 2]) == ":" && right_prec == 0) {
                size_t q_pos = find_ternary_question(pos - 2);
                if (q_pos != std::string::npos &&
                    probe.span_is_float(q_pos + 1, pos - 2, 0)) {
                    promote = true;
                }
            } else if (pos >= 1 && pos + 2 < code.size() &&
                       tok_sv(code[pos - 1]) == "?" && tok_sv(code[pos + 1]) == ":") {
                size_t branch_end = find_ternary_branch_end(pos + 2);
                if (probe.span_is_float(pos + 2, branch_end, 0)) {
                    promote = true;
                }
            } else if (pos >= 2 && pos + 2 < code.size() &&
                       (tok_sv(code[pos - 1]) == "+" || tok_sv(code[pos - 1]) == "-") &&
                       tok_sv(code[pos - 2]) == "?" && tok_sv(code[pos + 1]) == ":") {
                size_t branch_end = find_ternary_branch_end(pos + 2);
                if (probe.span_is_float(pos + 2, branch_end, 0)) {
                    promote = true;
                }
            }

            if (promote && promote_lit(ti)) {
                changed_this_round = true;
            }
        }

        if (!changed_this_round) break;
    }

    if (replacements.empty()) return src;

    std::string out;
    out.reserve(src.size() + replacements.size() * 4);
    size_t prev_end = 0;
    for (const auto& [ti, rep] : replacements) {
        const Token& tok = tokens[ti];
        if (tok.start > prev_end) {
            out.append(src, prev_end, tok.start - prev_end);
        }
        out.append(rep);
        prev_end = tok.start + tok.length;
    }
    if (prev_end < src.size()) {
        out.append(src, prev_end, src.size() - prev_end);
    }
    return out;
}

bool ParseMacroArgs(
    std::string_view s,
    size_t open_paren,
    std::vector<std::string_view>& out_args,
    size_t& out_close_paren) {
    out_args.clear();
    size_t depth = 0;
    size_t arg_start = open_paren + 1;
    for (size_t i = open_paren; i < s.size(); ++i) {
        char c = s[i];
        if (c == '(') {
            ++depth;
        } else if (c == ')') {
            if (depth == 0) return false;
            --depth;
            if (depth == 0) {
                out_args.push_back(s.substr(arg_start, i - arg_start));
                out_close_paren = i;
                return true;
            }
        } else if (c == ',' && depth == 1) {
            out_args.push_back(s.substr(arg_start, i - arg_start));
            arg_start = i + 1;
        }
    }
    return false;
}

std::string RenameFirstDeprecatedModFunction(const std::string& src) {
    auto tokens = TokenizeShader(src);
    auto tok_sv = [&](size_t idx) -> std::string_view {
        return std::string_view(src).substr(tokens[idx].start, tokens[idx].length);
    };
    std::vector<size_t> code;
    code.reserve(tokens.size());
    for (size_t i = 0; i < tokens.size(); ++i) {
        if (tokens[i].kind != TokKind::Comment && tokens[i].kind != TokKind::Directive) {
            code.push_back(i);
        }
    }
    for (size_t pos = 0; pos + 2 < code.size(); ++pos) {
        size_t t0 = code[pos];
        size_t t1 = code[pos + 1];
        size_t t2 = code[pos + 2];
        if (tokens[t0].kind == TokKind::Ident && tok_sv(t0) == "float" &&
            tokens[t1].kind == TokKind::Ident && tok_sv(t1) == "mod" &&
            tok_sv(t2) == "(") {
            std::string out = src;
            out.replace(tokens[t1].start, tokens[t1].length, "_deprFn_0");
            return out;
        }
    }
    return src;
}

std::string ExpandBlendOpacity(std::string_view input) {
    static constexpr std::string_view kNeedle = "BlendOpacity";
    std::string out;
    out.reserve(input.size() + 32);
    size_t pos = 0;
    bool line_start = true;
    bool ignore_next = false;

    while (pos < input.size()) {
        char c = input[pos];
        if (c == '\n') {
            line_start = true;
            ignore_next = false;
            out.push_back(c);
            ++pos;
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\r') {
            out.push_back(c);
            ++pos;
            continue;
        }
        // Preserve line comments verbatim.
        if (c == '/' && pos + 1 < input.size() && input[pos + 1] == '/') {
            size_t start = pos;
            pos += 2;
            while (pos < input.size() && input[pos] != '\n') ++pos;
            out.append(input.substr(start, pos - start));
            line_start = false;
            continue;
        }
        // Preserve block comments verbatim.
        if (c == '/' && pos + 1 < input.size() && input[pos + 1] == '*') {
            size_t start = pos;
            pos += 2;
            while (pos + 1 < input.size() && (input[pos] != '*' || input[pos + 1] != '/')) ++pos;
            pos = std::min(pos + 2, input.size());
            out.append(input.substr(start, pos - start));
            line_start = false;
            continue;
        }
        // Preserve string literals verbatim.
        if (c == '"' || c == '\'') {
            char quote = c;
            size_t start = pos++;
            while (pos < input.size()) {
                if (input[pos] == '\\' && pos + 1 < input.size()) {
                    pos += 2;
                    continue;
                }
                if (input[pos] == quote) {
                    ++pos;
                    break;
                }
                ++pos;
            }
            out.append(input.substr(start, pos - start));
            line_start = false;
            continue;
        }

        if (line_start && c == '#') {
            size_t k = pos + 1;
            while (k < input.size() && (input[k] == ' ' || input[k] == '\t')) ++k;
            if (input.substr(k, 6) == "define") {
                k += 6;
                size_t ws = 0;
                while (k < input.size() && (input[k] == ' ' || input[k] == '\t')) {
                    ++k;
                    ++ws;
                }
                if (ws > 0 && input.substr(k, kNeedle.size()) == kNeedle) {
                    ignore_next = true;
                }
            }
        }
        line_start = false;

        if (input.substr(pos).starts_with(kNeedle)) {
            if (ignore_next) {
                ignore_next = false;
                out.append(kNeedle);
                pos += kNeedle.size();
                continue;
            }
            bool prev_ok = (pos == 0) || !IsIdentChar(input[pos - 1]);
            size_t open_paren = pos + kNeedle.size();
            while (open_paren < input.size() &&
                   std::isspace(static_cast<unsigned char>(input[open_paren]))) {
                ++open_paren;
            }
            if (prev_ok && open_paren < input.size() && input[open_paren] == '(') {
                std::vector<std::string_view> args;
                size_t close_paren = 0;
                if (ParseMacroArgs(input, open_paren, args, close_paren) && args.size() == 4) {
                    std::string a = TrimAscii(args[0]);
                    std::string b = TrimAscii(args[1]);
                    std::string f = TrimAscii(args[2]);
                    std::string o = TrimAscii(args[3]);
                    out.append("mix(");
                    out.append(a);
                    out.push_back(',');
                    out.append(f);
                    out.push_back('(');
                    out.append(a);
                    out.push_back(',');
                    out.append(b);
                    out.append("),");
                    out.append(o);
                    out.push_back(')');
                    pos = close_paren + 1;
                    continue;
                }
            }
        }
        out.push_back(input[pos++]);
    }
    return out;
}

} // namespace

bool IsShaderPath(std::string_view rel_path) {
    return EndsWithIgnoreCase(rel_path, ".vert") ||
           EndsWithIgnoreCase(rel_path, ".frag") ||
           EndsWithIgnoreCase(rel_path, ".geom");
}

std::pair<std::string, bool> RewriteShaderForMobile(
    std::string_view rel_path,
    std::string_view source,
    uint64_t workshop_id,
    const std::optional<std::filesystem::path>& external_zcompat_dir) {
    std::string norm = NormalizeRelativeAssetRef(rel_path).value_or(std::string(rel_path));
    size_t last_slash = norm.rfind('/');
    std::string_view file_name = (last_slash == std::string::npos)
        ? std::string_view(norm)
        : std::string_view(norm).substr(last_slash + 1);
    size_t dot = file_name.rfind('.');
    std::string stem = AsciiLower(
        (dot == std::string_view::npos) ? file_name : file_name.substr(0, dot));

    // 0. Check zcompat Workshop shader override; fall through to standard mobile GLSL ES passes.
    std::string s;
    if (auto override_src = CheckZCompatOverride(norm, workshop_id, external_zcompat_dir)) {
        s = std::move(*override_src);
    } else {
        s.assign(source);
    }
    ReplaceAll(s, "\r\n", "\n");

    // 1. Rename user-defined `float mod(` -> `float _deprFn_0(` (comment- & directive-aware).
    s = RenameFirstDeprecatedModFunction(s);

    // 2. Relocate byte-0 `#include "common_blur.h"` below `uniform sampler2D g_Texture0;`.
    static constexpr std::string_view kCommonBlurInclude = "#include \"common_blur.h\"";
    if (s.starts_with(kCommonBlurInclude)) {
        ReplaceAll(s, "uniform sampler2D g_Texture0;", "");
        s.insert(0, "uniform sampler2D g_Texture0;\n");
    }

    // 3. Stem-specific Wallpaper Engine mobile compatibility patches.
    if (stem == "foliagesway") {
        if (s.find("offset = saturate((offset - v_Bounds.x) * v_Bounds.y);") != std::string::npos &&
            s.find("varying vec2 v_Bounds;") == std::string::npos) {
            ReplaceFirst(s, "uniform sampler2D g_Texture1;",
                         "varying vec2 v_Bounds;\nuniform sampler2D g_Texture1;");
        }
    } else if (stem == "blend") {
        ReplaceAll(s, "step(0, uv) * step(uv, 1)",
                   "step(CAST2(0.0), uv) * step(uv, CAST2(1.0))");
    } else if (stem == "shift_hue") {
        ReplaceAll(s, "albedo.rgb = mix(albedo, newAlbedo, mask)",
                   "albedo.rgb = mix(albedo.rgb, newAlbedo, mask)");
    } else if (stem == "xray") {
        if (s.find("varying float v_PointerScale;") != std::string::npos) {
            if (s.find("uniform vec4 g_PointerState;") == std::string::npos) {
                ReplaceFirst(s, "varying float v_PointerScale;",
                             "varying float v_PointerScale;\nuniform vec4 g_PointerState;");
            }
            if (s.find("g_PointerState.y") == std::string::npos) {
                if (s.find("unprojectedUVs += 0.5;") != std::string::npos) {
                    ReplaceAll(
                        s,
                        "unprojectedUVs += 0.5;",
                        "unprojectedUVs *= CAST2(1.0 / max(0.00001, g_PointerState.y));\n"
                        "unprojectedUVs += 0.5;");
                } else {
                    static constexpr std::string_view kPtrScale =
                        "unprojectedUVs *= v_PointerScale * vec2(1.0, v_PointerUV.w);";
                    ReplaceFirst(
                        s,
                        kPtrScale,
                        "unprojectedUVs *= v_PointerScale * vec2(1.0, v_PointerUV.w);\n"
                        "\tunprojectedUVs *= CAST2(1.0 / max(0.00001, g_PointerState.y));");
                }
            }
        }
        if (s.find("uniform mat4 g_ModelViewProjectionMatrixInverse;") != std::string::npos &&
            s.find("g_ModelViewProjectionMatrixInverse).xyw") != std::string::npos &&
            s.find("v_PointerUV.xy *= 1.0 / g_Texture0Resolution.xy;") != std::string::npos) {
            if (s.find("uniform mat4 g_EffectTextureProjectionMatrixInverse;") ==
                std::string::npos) {
                ReplaceFirst(
                    s,
                    "uniform mat4 g_ModelViewProjectionMatrixInverse;",
                    "uniform mat4 g_ModelViewProjectionMatrixInverse;\n"
                    "uniform mat4 g_EffectTextureProjectionMatrixInverse;");
            }
            ReplaceAll(s, "g_ModelViewProjectionMatrixInverse).xyw",
                       "g_EffectTextureProjectionMatrixInverse).xyw");
            ReplaceAll(s, "v_PointerUV.xy *= 1.0 / g_Texture0Resolution.xy;",
                       "v_PointerUV.xy *= 0.5;");
        }
    } else if (stem == "perspective") {
        static const std::regex kPerspectiveMix(
            R"(\bmix\s*\(\s*-1(?:\.0*)?[fF]?\s*,\s*1(?:\.0*)?[fF]?\s*,)");
        if (s.find("uniform vec4 g_Texture0Resolution;") != std::string::npos &&
            std::regex_search(s, kPerspectiveMix)) {
            if (s.find("uniform float g_TextureReductionScale;") == std::string::npos) {
                ReplaceFirst(
                    s,
                    "uniform vec4 g_Texture0Resolution;",
                    "uniform vec4 g_Texture0Resolution;\n"
                    "uniform float g_TextureReductionScale;");
            }
            s = std::regex_replace(
                s, kPerspectiveMix, "mix(-g_TextureReductionScale, g_TextureReductionScale,");
        }
    } else if (stem == "shine_cast" || stem == "godrays_cast") {
        // Keep `const int sampleCount` and `for (int i = ...)` as integers, and cast only at
        // the float computation sites so array lengths and integer subscripts stay valid.
        ReplaceAll(s, "const float sampleDrop = sampleCount - 1;",
                   "const float sampleDrop = float(sampleCount - 1);");
        ReplaceAll(s, "albedo += sample * (i / sampleDrop);",
                   "albedo += sample * (float(i) / sampleDrop);");
    } else if (stem == "skew") {
        if (s.find("vec2 textureScale = g_Texture0Resolution.zw;") != std::string::npos &&
            s.find("uniform vec4 g_Texture0Resolution;") != std::string::npos) {
            if (s.find("uniform float g_TextureReductionScale;") == std::string::npos) {
                ReplaceFirst(
                    s,
                    "uniform vec4 g_Texture0Resolution;",
                    "uniform vec4 g_Texture0Resolution;\n"
                    "uniform float g_TextureReductionScale;");
            }
            ReplaceAll(s, "vec2 textureScale = g_Texture0Resolution.zw;",
                       "vec2 textureScale = g_Texture0Resolution.zw * g_TextureReductionScale;");
        }
    }

    // 4. Safe type-aware GLSL ES token pass.
    s = NormalizeTokensForMobileGlslEs(s);

    // 5. Expand BlendOpacity(a, b, f, o) -> mix(a,f(a,b),o).
    if (s.find("BlendOpacity") != std::string::npos) {
        s = ExpandBlendOpacity(s);
    }

    // 6. Emit CRLF line endings matching wallpaperui.exe.
    std::string crlf;
    crlf.reserve(s.size() + 64);
    for (char c : s) {
        if (c == '\n') {
            crlf.push_back('\r');
        }
        crlf.push_back(c);
    }

    bool changed = (crlf != source);
    return {std::move(crlf), changed};
}

} // namespace mirage::mobile
