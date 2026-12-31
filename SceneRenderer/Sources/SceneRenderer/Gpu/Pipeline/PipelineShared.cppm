module;

export module sr.render:pass_common;
import rstd.cppstd;
import sr.types;
import sr.scene;

export namespace sr::render
{

inline bool UsesBlending(BlendMode mode) {
    return mode == BlendMode::Translucent || mode == BlendMode::Additive;
}

inline bool UsesCoverage(BlendMode mode) {
    return mode == BlendMode::AlphaToCoverage;
}

inline bool PreservesColor(BlendMode mode) {
    return UsesBlending(mode) || UsesCoverage(mode);
}

inline bool IsDepthWritingBlendMode(BlendMode bm) {
    switch (bm) {
    case BlendMode::Disable:
    case BlendMode::AlphaToCoverage:
    case BlendMode::Normal: return true;
    case BlendMode::Additive:
    case BlendMode::Translucent: return false;
    }
    return false;
}

inline bool EffectiveDepthWrite(const SceneMaterial& material) {
    return material.depth_write && IsDepthWritingBlendMode(material.blenmode);
}

inline bool UsesDepthAttachment(const SceneMaterial& material) {
    return material.depth_test || EffectiveDepthWrite(material);
}

inline std::string MsaaTwinName(std::string_view tex_name, unsigned samples) {
    return std::string(tex_name) + "::msaa" + std::to_string((unsigned)samples);
}

} // namespace sr::render
