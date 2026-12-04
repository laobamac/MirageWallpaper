//
//  Mirage Wallpaper
//
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "SceneDeps.hpp"

#include "JsonCompat.hpp"
#include "MobileInternal.hpp"

#include <algorithm>
#include <cctype>
#include <map>
#include <set>

namespace mirage::mobile {

namespace {

constexpr size_t kMaxWalkFiles = 50000;
constexpr size_t kMaxCrawlDepth = 64;

std::vector<CollectedFile> WalkDirSafe(const std::filesystem::path& root) {
    auto canon_root = CanonicalPath(root);
    if (!canon_root) return {};
    std::string root_prefix = canon_root->string();
    if (!root_prefix.empty() && root_prefix.back() != '/') root_prefix.push_back('/');

    std::vector<CollectedFile> out;
    std::error_code ec;
    auto options = std::filesystem::directory_options::skip_permission_denied;
    for (std::filesystem::recursive_directory_iterator it(*canon_root, options, ec), end;
         !ec && it != end; it.increment(ec)) {
        if (out.size() >= kMaxWalkFiles) break;
        if (it.depth() > static_cast<int>(kMaxCrawlDepth)) {
            it.disable_recursion_pending();
            continue;
        }
        std::error_code st_ec;
        auto status = it->symlink_status(st_ec);
        if (st_ec || std::filesystem::is_symlink(status)) {
            // Never follow symlinks inside untrusted Workshop packages.
            continue;
        }
        if (!std::filesystem::is_regular_file(status)) continue;

        auto canon_file = CanonicalPath(it->path());
        if (!canon_file) continue;
        std::string fstr = canon_file->string();
        if (fstr.size() <= root_prefix.size() || !fstr.starts_with(root_prefix)) {
            continue;
        }
        std::string rel = fstr.substr(root_prefix.size());
        auto safe_rel = NormalizeSafeArchivePath(rel);
        if (!safe_rel) continue;
        out.push_back(CollectedFile{std::move(*safe_rel), std::move(*canon_file)});
    }
    std::sort(out.begin(), out.end(), [](const CollectedFile& a, const CollectedFile& b) {
        return a.rel_path < b.rel_path;
    });
    return out;
}

void ExtractShaderIncludes(std::string_view text, std::vector<std::string>& out) {
    size_t pos = 0;
    while (pos < text.size()) {
        size_t line_end = text.find('\n', pos);
        if (line_end == std::string_view::npos) line_end = text.size();
        std::string_view line = text.substr(pos, line_end - pos);
        if (!line.empty() && line.back() == '\r') line.remove_suffix(1);

        size_t cur = 0;
        while (cur < line.size() && (line[cur] == ' ' || line[cur] == '\t')) ++cur;
        if (cur < line.size() && line[cur] == '#') {
            ++cur;
            while (cur < line.size() && (line[cur] == ' ' || line[cur] == '\t')) ++cur;
            static constexpr std::string_view kInclude = "include";
            if (cur + kInclude.size() < line.size() &&
                line.substr(cur, kInclude.size()) == kInclude &&
                (line[cur + kInclude.size()] == ' ' || line[cur + kInclude.size()] == '\t')) {
                cur += kInclude.size();
                while (cur < line.size() && (line[cur] == ' ' || line[cur] == '\t')) ++cur;
                if (cur < line.size() && (line[cur] == '"' || line[cur] == '<')) {
                    char close_ch = (line[cur] == '"') ? '"' : '>';
                    ++cur;
                    size_t end_q = line.find(close_ch, cur);
                    if (end_q != std::string_view::npos && end_q > cur) {
                        out.emplace_back(line.substr(cur, end_q - cur));
                    }
                }
            }
        }
        pos = (line_end < text.size()) ? (line_end + 1) : text.size();
    }
}

bool IsJsIdentChar(char c) noexcept {
    unsigned char u = static_cast<unsigned char>(c);
    return std::isalnum(u) || c == '_' || c == '$';
}

size_t SkipAsciiSpace(std::string_view s, size_t pos) noexcept {
    while (pos < s.size() &&
           (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n')) {
        ++pos;
    }
    return pos;
}

void ExtractRegisterAssetFromScript(
    std::string_view script,
    std::vector<std::string>& out,
    bool allow_json_escaped_quotes = false) {
    static constexpr std::string_view kEngine = "engine";
    static constexpr std::string_view kMethod = "registerAsset";

    size_t pos = 0;
    while (pos < script.size()) {
        size_t eng = script.find(kEngine, pos);
        if (eng == std::string_view::npos) break;
        if (eng > 0 && IsJsIdentChar(script[eng - 1])) {
            pos = eng + 1;
            continue;
        }
        size_t cur = SkipAsciiSpace(script, eng + kEngine.size());
        if (cur >= script.size() || script[cur] != '.') {
            pos = eng + kEngine.size();
            continue;
        }
        cur = SkipAsciiSpace(script, cur + 1);
        if (cur + kMethod.size() > script.size() ||
            script.substr(cur, kMethod.size()) != kMethod) {
            pos = eng + kEngine.size();
            continue;
        }
        cur += kMethod.size();
        if (cur < script.size() && IsJsIdentChar(script[cur])) {
            pos = eng + kEngine.size();
            continue;
        }
        cur = SkipAsciiSpace(script, cur);
        if (cur >= script.size() || script[cur] != '(') {
            pos = cur;
            continue;
        }
        cur = SkipAsciiSpace(script, cur + 1);
        if (cur >= script.size()) break;

        bool escaped_dquote = false;
        char quote = '\0';
        if (allow_json_escaped_quotes && cur + 1 < script.size() &&
            script[cur] == '\\' && script[cur + 1] == '"') {
            escaped_dquote = true;
            quote = '"';
            cur += 2;
        } else if (script[cur] == '"' || script[cur] == '\'' || script[cur] == '`') {
            quote = script[cur];
            ++cur;
        } else {
            pos = cur;
            continue;
        }

        std::string extracted;
        bool valid = false;
        while (cur < script.size()) {
            char c = script[cur];
            if (c == '\0' || c == '\r' || c == '\n') {
                break;
            }
            if (quote == '`' && c == '$' && cur + 1 < script.size() && script[cur + 1] == '{') {
                break;
            }
            if (escaped_dquote) {
                if (c == '\\' && cur + 1 < script.size()) {
                    char next = script[cur + 1];
                    if (next == '"') {
                        cur += 2;
                        valid = true;
                        break;
                    }
                    if (next == '\\' || next == '/' || next == '\'' || next == '`') {
                        extracted.push_back(next);
                        cur += 2;
                        continue;
                    }
                    if (next == 'n' || next == 'r' || next == '0') {
                        break;
                    }
                    extracted.push_back(next);
                    cur += 2;
                    continue;
                }
                if (c == '"') {
                    // Terminated outer JSON string before closing inner `\"` quote.
                    break;
                }
            } else {
                if (c == '\\' && cur + 1 < script.size()) {
                    char next = script[cur + 1];
                    if (next == 'n' || next == 'r' || next == '0') {
                        break;
                    }
                    extracted.push_back(next);
                    cur += 2;
                    continue;
                }
                if (c == quote) {
                    ++cur;
                    valid = true;
                    break;
                }
            }
            extracted.push_back(c);
            ++cur;
        }
        if (valid && !extracted.empty()) {
            out.push_back(std::move(extracted));
        }
        pos = cur;
    }
}

void ExtractRegisterAssetFromJsonValue(
    const Json& val,
    std::vector<std::string>& out,
    size_t depth = 0) {
    if (depth > 128) return;
    if (val.is_string()) {
        const std::string& s = val.get_ref<const std::string&>();
        if (s.find("registerAsset") != std::string::npos) {
            ExtractRegisterAssetFromScript(s, out, false);
        }
    } else if (val.is_array()) {
        for (const auto& elem : val) {
            ExtractRegisterAssetFromJsonValue(elem, out, depth + 1);
        }
    } else if (val.is_object()) {
        for (const auto& [_, elem] : val.items()) {
            ExtractRegisterAssetFromJsonValue(elem, out, depth + 1);
        }
    }
}

void ExtractMdlMaterials(std::string_view raw, std::vector<std::string>& out) {
    static constexpr std::string_view kPrefix = "materials";
    static constexpr std::string_view kSuffix = ".json";
    constexpr size_t kMaxPathLen = 1024;

    size_t pos = 0;
    while (pos + kPrefix.size() + 1 + kSuffix.size() <= raw.size()) {
        // Case-insensitive search for "materials/" or "materials\".
        unsigned char c0 = static_cast<unsigned char>(raw[pos]);
        if (c0 != 'm' && c0 != 'M') {
            ++pos;
            continue;
        }
        if (!AsciiEqualsIgnoreCase(raw.substr(pos, kPrefix.size()), kPrefix) ||
            (raw[pos + kPrefix.size()] != '/' && raw[pos + kPrefix.size()] != '\\')) {
            ++pos;
            continue;
        }

        size_t limit = std::min(raw.size(), pos + kMaxPathLen);
        size_t end = pos + kPrefix.size() + 1;
        while (end < limit) {
            unsigned char b = static_cast<unsigned char>(raw[end]);
            if (b < 0x20 || b == 0x7f || b == '"' || b == '\'') break;
            ++end;
        }

        std::string_view span = raw.substr(pos, end - pos);
        for (size_t k = kPrefix.size() + 1; k + kSuffix.size() <= span.size(); ++k) {
            if (span[k] == '.' && AsciiEqualsIgnoreCase(span.substr(k, kSuffix.size()), kSuffix)) {
                out.emplace_back(span.substr(0, k + kSuffix.size()));
            }
        }
        pos = end;
    }
}

bool IsExcludedEditorFile(std::string_view lower) {
    return lower.ends_with(".pkg") ||
           lower.ends_with(".mpkg") ||
           lower.ends_with(".tex-json") ||
           lower.ends_with(".dxs") ||
           lower.starts_with("shaders/blobssm");
}

std::optional<std::string> ReadTextFileBounded(
    const std::filesystem::path& path,
    uint64_t max_bytes) {
    std::error_code ec;
    auto sz = std::filesystem::file_size(path, ec);
    if (ec || sz == 0 || sz > max_bytes) return std::nullopt;
    try {
        auto bytes = ReadFileBytes(path, max_bytes);
        return std::string(bytes.begin(), bytes.end());
    } catch (const ConvertError&) {
        return std::nullopt;
    }
}

class SceneDepCrawler {
public:
    explicit SceneDepCrawler(const std::filesystem::path& root) {
        auto all = WalkDirSafe(root);
        for (auto& f : all) {
            index_[AsciiLower(f.rel_path)] = std::move(f);
        }
    }

    void CrawlScene(std::string_view scene_rel) {
        auto norm = NormalizeRelativeAssetRef(scene_rel);
        if (!norm) return;
        if (!visited_scenes_.insert(AsciiLower(*norm)).second) return;
        auto added = AddFile(*norm);
        if (!added) return;
        auto doc = ReadJsonFile(added->full_path);
        if (!doc || !doc->is_object()) return;

        if (auto cam = doc->find("camera"); cam != doc->end() && cam->is_object()) {
            if (auto paths = cam->find("paths"); paths != cam->end() && paths->is_array()) {
                for (const auto& p : *paths) {
                    if (p.is_string()) {
                        AddFile(p.get_ref<const std::string&>());
                    } else if (p.is_object()) {
                        if (auto f = p.find("file"); f != p.end() && f->is_string()) {
                            AddFile(f->get_ref<const std::string&>());
                        }
                    }
                }
            }
        }

        if (auto objects = doc->find("objects"); objects != doc->end() && objects->is_array()) {
            for (const auto& obj : *objects) {
                if (obj.is_object()) CrawlSceneObject(obj);
            }
        }
    }

    void CrawlRegisteredAssets() {
        std::set<std::string> scanned_jsons;
        for (size_t pass = 0; pass < 16; ++pass) {
            std::vector<CollectedFile> pending;
            for (const auto& [rel, full] : collected_) {
                std::string lower = AsciiLower(rel);
                if (lower.ends_with(".json") && !scanned_jsons.contains(lower)) {
                    pending.push_back(CollectedFile{rel, full});
                }
            }
            if (pending.empty()) break;

            std::vector<std::string> discovered;
            for (const auto& item : pending) {
                scanned_jsons.insert(AsciiLower(item.rel_path));
                std::vector<std::string> raw_refs;
                if (auto doc = ReadJsonFile(item.full_path)) {
                    ExtractRegisterAssetFromJsonValue(*doc, raw_refs);
                } else if (auto text = ReadTextFileBounded(
                               item.full_path, 32ULL * 1024ULL * 1024ULL)) {
                    ExtractRegisterAssetFromScript(*text, raw_refs, true);
                }
                for (const auto& raw_ref : raw_refs) {
                    if (auto ref = NormalizeRelativeAssetRef(raw_ref)) {
                        discovered.push_back(std::move(*ref));
                    }
                }
            }
            if (discovered.empty()) break;
            for (const auto& asset : discovered) {
                CrawlGenericAsset(asset, 0);
            }
        }
    }

    std::vector<CollectedFile> Finish() {
        std::vector<CollectedFile> out;
        out.reserve(collected_.size());
        for (auto& [rel, full] : collected_) {
            out.push_back(CollectedFile{rel, full});
        }
        return out;
    }

private:
    std::optional<CollectedFile> ResolveExisting(std::string_view rel) const {
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm) return std::nullopt;
        auto it = index_.find(AsciiLower(*norm));
        if (it == index_.end()) return std::nullopt;
        return it->second;
    }

    std::optional<CollectedFile> AddFile(std::string_view rel) {
        auto found = ResolveExisting(rel);
        if (!found) return std::nullopt;
        std::string lower = AsciiLower(found->rel_path);
        if (IsExcludedEditorFile(lower)) return std::nullopt;
        collected_[found->rel_path] = found->full_path;
        return found;
    }

    std::optional<Json> ReadJsonFile(const std::filesystem::path& p) const {
        std::error_code ec;
        auto sz = std::filesystem::file_size(p, ec);
        if (ec || sz == 0 || sz > 32ULL * 1024ULL * 1024ULL) return std::nullopt;
        try {
            auto bytes = ReadFileBytes(p, 32ULL * 1024ULL * 1024ULL);
            return ParseJsonLenient(bytes);
        } catch (const ConvertError&) {
            return std::nullopt;
        }
    }

    void CrawlSceneObject(const Json& obj) {
        auto get_str = [&](const char* key) -> std::optional<std::string_view> {
            auto it = obj.find(key);
            if (it != obj.end() && it->is_string()) {
                return std::string_view(it->get_ref<const std::string&>());
            }
            return std::nullopt;
        };

        if (auto s = get_str("model")) CrawlModel(*s, 0);
        if (auto s = get_str("skin")) {
            CrawlMaterial(*s, 0);
            AddFile(*s);
        }
        if (auto s = get_str("particle")) CrawlParticle(*s, 0);

        if (auto it = obj.find("dependencies"); it != obj.end() && it->is_array()) {
            for (const auto& d : *it) {
                if (d.is_string()) CrawlGenericAsset(d.get_ref<const std::string&>(), 0);
            }
        }
        if (auto s = get_str("mask")) CrawlTexture(*s);
        if (auto s = get_str("sprite")) CrawlMaterial(*s, 0);
        if (auto s = get_str("image")) CrawlImageLayer(*s, 0);

        if (auto it = obj.find("instance"); it != obj.end()) {
            if (it->is_string()) {
                CrawlGenericAsset(it->get_ref<const std::string&>(), 0);
            } else if (it->is_object()) {
                CrawlPassLike(*it, 0);
            }
        }

        if (auto it = obj.find("sound"); it != obj.end()) {
            if (it->is_array()) {
                for (const auto& s : *it) {
                    if (s.is_string()) CrawlPrefixedFile("sounds", s.get_ref<const std::string&>());
                }
            } else if (it->is_string()) {
                CrawlPrefixedFile("sounds", it->get_ref<const std::string&>());
            }
        }

        if (auto s = get_str("font")) CrawlPrefixedFile("fonts", *s);
        if (auto it = obj.find("text"); it != obj.end() && it->is_object()) {
            if (auto f = it->find("font"); f != it->end() && f->is_string()) {
                CrawlPrefixedFile("fonts", f->get_ref<const std::string&>());
            }
        }

        if (auto s = get_str("cookie")) CrawlTexture(*s);
        if (auto it = obj.find("light"); it != obj.end() && it->is_object()) {
            if (auto c = it->find("cookie"); c != it->end() && c->is_string()) {
                CrawlTexture(c->get_ref<const std::string&>());
            }
        }

        if (auto s = get_str("path")) AddFile(*s);

        if (auto it = obj.find("effects"); it != obj.end() && it->is_array()) {
            for (const auto& eff : *it) {
                if (!eff.is_object()) continue;
                if (auto ef = eff.find("file"); ef != eff.end() && ef->is_string()) {
                    CrawlEffect(ef->get_ref<const std::string&>(), 0);
                }
                if (auto passes = eff.find("passes"); passes != eff.end() && passes->is_array()) {
                    for (const auto& pass : *passes) {
                        if (pass.is_object()) CrawlPassLike(pass, 0);
                    }
                }
            }
        }

        if (auto s = get_str("material")) CrawlMaterial(*s, 0);
    }

    void CrawlImageLayer(std::string_view rel, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm || !visited_images_.insert(AsciiLower(*norm)).second) return;
        auto added = AddFile(*norm);
        if (!added) return;
        auto doc = ReadJsonFile(added->full_path);
        if (!doc || !doc->is_object()) return;
        if (auto it = doc->find("material"); it != doc->end() && it->is_string()) {
            CrawlMaterial(it->get_ref<const std::string&>(), depth + 1);
        }
        if (auto it = doc->find("puppet"); it != doc->end() && it->is_string()) {
            CrawlModel(it->get_ref<const std::string&>(), depth + 1);
        }
        if (auto it = doc->find("passes"); it != doc->end() && it->is_array()) {
            for (const auto& p : *it) {
                if (p.is_object()) CrawlPassLike(p, depth + 1);
            }
        }
    }

    void CrawlModel(std::string_view rel, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm || !visited_models_.insert(AsciiLower(*norm)).second) return;
        auto added = AddFile(*norm);
        if (!added) return;

        if (EndsWithIgnoreCase(added->rel_path, ".json")) {
            if (auto doc = ReadJsonFile(added->full_path); doc && doc->is_object()) {
                if (auto it = doc->find("material"); it != doc->end() && it->is_string()) {
                    CrawlMaterial(it->get_ref<const std::string&>(), depth + 1);
                }
                if (auto it = doc->find("puppet"); it != doc->end() && it->is_string()) {
                    CrawlModel(it->get_ref<const std::string&>(), depth + 1);
                }
                if (auto it = doc->find("mdl"); it != doc->end() && it->is_string()) {
                    CrawlModel(it->get_ref<const std::string&>(), depth + 1);
                }
                if (auto it = doc->find("file"); it != doc->end() && it->is_string()) {
                    CrawlModel(it->get_ref<const std::string&>(), depth + 1);
                }
            }
            if (added->rel_path.size() > 5) {
                std::string stem = added->rel_path.substr(0, added->rel_path.size() - 5);
                CrawlModel(stem + ".mdl", depth + 1);
            }
        } else if (EndsWithIgnoreCase(added->rel_path, ".mdl")) {
            if (auto raw = ReadTextFileBounded(added->full_path, 32ULL * 1024ULL * 1024ULL)) {
                std::vector<std::string> mat_refs;
                ExtractMdlMaterials(*raw, mat_refs);
                for (const auto& mat : mat_refs) {
                    CrawlMaterial(mat, depth + 1);
                }
            }
        }
    }

    void CrawlParticle(std::string_view rel, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm || !visited_particles_.insert(AsciiLower(*norm)).second) return;
        auto added = AddFile(*norm);
        if (!added) return;
        auto doc = ReadJsonFile(added->full_path);
        if (!doc || !doc->is_object()) return;
        if (auto it = doc->find("material"); it != doc->end() && it->is_string()) {
            CrawlMaterial(it->get_ref<const std::string&>(), depth + 1);
        }
        if (auto it = doc->find("children"); it != doc->end() && it->is_array()) {
            for (const auto& ch : *it) {
                if (ch.is_object()) {
                    if (auto n = ch.find("name"); n != ch.end() && n->is_string()) {
                        CrawlParticle(n->get_ref<const std::string&>(), depth + 1);
                    }
                }
            }
        }
    }

    void CrawlEffect(std::string_view rel, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm || !visited_effects_.insert(AsciiLower(*norm)).second) return;
        auto added = AddFile(*norm);
        if (!added) return;
        auto doc = ReadJsonFile(added->full_path);
        if (!doc || !doc->is_object()) return;
        if (auto it = doc->find("passes"); it != doc->end() && it->is_array()) {
            for (const auto& p : *it) {
                if (p.is_object()) CrawlPassLike(p, depth + 1);
            }
        }
    }

    void CrawlMaterial(std::string_view rel, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm) return;
        std::vector<std::string> candidates;
        candidates.push_back(*norm);
        if (EndsWithIgnoreCase(*norm, ".json")) {
            candidates.push_back("materials/" + *norm);
        } else {
            candidates.push_back(*norm + ".json");
        }
        candidates.push_back("materials/" + *norm + ".json");

        std::optional<std::string> resolved;
        for (const auto& c : candidates) {
            if (ResolveExisting(c)) {
                resolved = c;
                break;
            }
        }
        if (!resolved || !visited_materials_.insert(AsciiLower(*resolved)).second) return;
        auto added = AddFile(*resolved);
        if (!added) return;
        auto doc = ReadJsonFile(added->full_path);
        if (!doc || !doc->is_object()) return;
        if (auto it = doc->find("passes"); it != doc->end() && it->is_array()) {
            for (const auto& p : *it) {
                if (p.is_object()) CrawlPassLike(p, depth + 1);
            }
        }
        if (auto it = doc->find("assets"); it != doc->end() && it->is_array()) {
            for (const auto& a : *it) {
                if (a.is_string()) CrawlGenericAsset(a.get_ref<const std::string&>(), depth + 1);
            }
        }
    }

    void CrawlPassLike(const Json& pass, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        if (auto it = pass.find("material"); it != pass.end() && it->is_string()) {
            CrawlMaterial(it->get_ref<const std::string&>(), depth + 1);
        }
        if (auto it = pass.find("shader"); it != pass.end() && it->is_string()) {
            CrawlShader(it->get_ref<const std::string&>(), depth + 1);
        }
        if (auto it = pass.find("textures"); it != pass.end() && it->is_array()) {
            for (const auto& t : *it) {
                if (t.is_string()) CrawlTexture(t.get_ref<const std::string&>());
            }
        }
        if (auto it = pass.find("assets"); it != pass.end() && it->is_array()) {
            for (const auto& a : *it) {
                if (a.is_string()) CrawlGenericAsset(a.get_ref<const std::string&>(), depth + 1);
            }
        }
    }

    void CrawlTexture(std::string_view tex_ref) {
        auto norm = NormalizeRelativeAssetRef(tex_ref);
        if (!norm || StartsWithIgnoreCase(*norm, "_rt_")) return;
        std::vector<std::string> candidates;
        if (EndsWithIgnoreCase(*norm, ".tex")) {
            if (StartsWithIgnoreCase(*norm, "materials/")) {
                candidates.push_back(*norm);
            } else {
                candidates.push_back(*norm);
                candidates.push_back("materials/" + *norm);
            }
        } else if (StartsWithIgnoreCase(*norm, "materials/")) {
            candidates.push_back(*norm + ".tex");
            candidates.push_back(*norm);
        } else {
            candidates.push_back("materials/" + *norm + ".tex");
            candidates.push_back(*norm + ".tex");
            candidates.push_back("materials/" + *norm);
            candidates.push_back(*norm);
        }
        for (const auto& c : candidates) {
            if (AddFile(c)) break;
        }
    }

    void CrawlShader(std::string_view shader_ref, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(shader_ref);
        if (!norm) return;
        std::string_view base = *norm;
        if (StartsWithIgnoreCase(base, "shaders/")) base.remove_prefix(8);
        std::string stem(base);
        for (std::string_view ext : {".vert", ".frag", ".geom"}) {
            if (EndsWithIgnoreCase(stem, ext)) {
                stem.resize(stem.size() - ext.size());
                break;
            }
        }
        for (const char* ext : {"vert", "frag", "geom"}) {
            CrawlShaderFile("shaders/" + stem + "." + ext, depth + 1);
        }
        CrawlShaderFile(*norm, depth + 1);
    }

    void CrawlShaderFile(std::string_view rel, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(rel);
        if (!norm || !visited_shaders_.insert(AsciiLower(*norm)).second) return;
        auto added = AddFile(*norm);
        if (!added) return;
        auto text = ReadTextFileBounded(added->full_path, 8ULL * 1024ULL * 1024ULL);
        if (!text) return;

        std::string parent_dir;
        if (size_t slash = added->rel_path.rfind('/'); slash != std::string::npos) {
            parent_dir = added->rel_path.substr(0, slash);
        }

        std::vector<std::string> includes;
        ExtractShaderIncludes(*text, includes);
        for (const auto& inc_raw : includes) {
            auto inc_norm = NormalizeRelativeAssetRef(inc_raw);
            if (!inc_norm) continue;
            std::vector<std::string> candidates;
            if (!parent_dir.empty()) candidates.push_back(parent_dir + "/" + *inc_norm);
            candidates.push_back("shaders/" + *inc_norm);
            candidates.push_back(*inc_norm);
            for (const auto& c : candidates) {
                if (ResolveExisting(c)) {
                    CrawlShaderFile(c, depth + 1);
                    break;
                }
            }
        }
    }

    void CrawlPrefixedFile(std::string_view folder, std::string_view asset_ref) {
        auto norm = NormalizeRelativeAssetRef(asset_ref);
        if (!norm) return;
        std::string prefix = std::string(folder) + "/";
        if (!AddFile(*norm) && !StartsWithIgnoreCase(*norm, prefix)) {
            AddFile(prefix + *norm);
        }
    }

    void CrawlGenericAsset(std::string_view raw, size_t depth) {
        if (depth > kMaxCrawlDepth) return;
        auto norm = NormalizeRelativeAssetRef(raw);
        if (!norm) return;
        if (StartsWithIgnoreCase(*norm, "models/")) {
            if (EndsWithIgnoreCase(*norm, ".mdl")) {
                CrawlModel(*norm, depth + 1);
            } else {
                CrawlImageLayer(*norm, depth + 1);
                CrawlModel(*norm, depth + 1);
            }
        } else if (StartsWithIgnoreCase(*norm, "materials/")) {
            if (EndsWithIgnoreCase(*norm, ".json")) {
                CrawlMaterial(*norm, depth + 1);
            } else {
                CrawlTexture(*norm);
            }
        } else if (StartsWithIgnoreCase(*norm, "particles/")) {
            CrawlParticle(*norm, depth + 1);
        } else if (StartsWithIgnoreCase(*norm, "effects/")) {
            CrawlEffect(*norm, depth + 1);
        } else if (StartsWithIgnoreCase(*norm, "shaders/")) {
            CrawlShader(*norm, depth + 1);
        } else if (StartsWithIgnoreCase(*norm, "sounds/")) {
            CrawlPrefixedFile("sounds", *norm);
        } else if (StartsWithIgnoreCase(*norm, "fonts/")) {
            CrawlPrefixedFile("fonts", *norm);
        } else {
            AddFile(*norm);
        }
    }

    std::map<std::string, CollectedFile> index_;
    std::map<std::string, std::filesystem::path> collected_;
    std::set<std::string> visited_materials_;
    std::set<std::string> visited_models_;
    std::set<std::string> visited_particles_;
    std::set<std::string> visited_images_;
    std::set<std::string> visited_effects_;
    std::set<std::string> visited_shaders_;
    std::set<std::string> visited_scenes_;
};

std::vector<CollectedFile> CollectAllNonEditorFiles(const std::filesystem::path& project_dir) {
    auto all = WalkDirSafe(project_dir);
    std::set<std::string> compiled_tex_stems;
    for (const auto& f : all) {
        std::string lower = AsciiLower(f.rel_path);
        if (lower.ends_with(".tex") && lower.size() > 4) {
            compiled_tex_stems.insert(lower.substr(0, lower.size() - 4));
        }
    }

    std::map<std::string, std::filesystem::path> map;
    for (const auto& f : all) {
        // Skip hidden files/directories.
        bool hidden = false;
        size_t pos = 0;
        while (pos < f.rel_path.size()) {
            if (f.rel_path[pos] == '.') {
                hidden = true;
                break;
            }
            size_t slash = f.rel_path.find('/', pos);
            if (slash == std::string::npos) break;
            pos = slash + 1;
        }
        if (hidden) continue;

        std::string lower = AsciiLower(f.rel_path);
        if (IsExcludedEditorFile(lower) ||
            lower.ends_with(".psd") ||
            lower.ends_with(".xcf") ||
            lower.ends_with(".blend") ||
            lower.ends_with(".fbx") ||
            lower.ends_with(".3ds") ||
            lower.ends_with(".dae") ||
            lower.ends_with(".obj")) {
            continue;
        }
        if (lower.find('/') == std::string::npos && lower.starts_with("preview.")) {
            continue;
        }
        if (lower.starts_with("materials/")) {
            if (size_t dot = lower.rfind('.'); dot != std::string::npos) {
                std::string_view ext = std::string_view(lower).substr(dot + 1);
                bool raw_img = (ext == "png" || ext == "jpg" || ext == "jpeg" || ext == "tga" ||
                                ext == "bmp" || ext == "gif" || ext == "webp" ||
                                ext == "tif" || ext == "tiff");
                if (raw_img && compiled_tex_stems.contains(lower.substr(0, dot))) {
                    continue;
                }
            }
        }
        map[f.rel_path] = f.full_path;
    }

    std::vector<CollectedFile> out;
    out.reserve(map.size());
    for (auto& [rel, full] : map) {
        out.push_back(CollectedFile{rel, full});
    }
    return out;
}

} // namespace

std::vector<CollectedFile> CrawlSceneDependencies(
    const std::filesystem::path& project_dir,
    std::string_view scene_rel) {
    SceneDepCrawler crawler(project_dir);
    crawler.CrawlScene(scene_rel);
    crawler.CrawlRegisteredAssets();
    return crawler.Finish();
}

std::vector<CollectedFile> CollectLooseProjectFiles(
    const std::filesystem::path& project_dir,
    std::string_view scene_file_rel,
    bool include_all_non_editor) {
    if (!include_all_non_editor) {
        std::string rel = scene_file_rel.empty()
            ? std::string("scene.json")
            : std::string(scene_file_rel);
        if (ResolveContainedFile(project_dir, rel).has_value()) {
            auto crawled = CrawlSceneDependencies(project_dir, rel);
            if (!crawled.empty()) return crawled;
        }
    }
    return CollectAllNonEditorFiles(project_dir);
}

} // namespace mirage::mobile
