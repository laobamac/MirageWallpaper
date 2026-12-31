module;

#include <rstd/macro.hpp>

export module sr.render:resource;
import sr.core;
import rstd.log;
import rstd.cppstd;
import sr.types;
import sr.scene;

export namespace sr::render
{

enum TextureUsage : unsigned {
    Sampled = 1,
    Attachment = 2,
    CopySource = 4,
    CopyDestination = 8
};

struct TextureKey {
    i32 width {};
    i32 height {};
    TextureFormat format {};
    TextureSample sample {};
    unsigned mipmap_level { 1 };
    unsigned samples { 1 };
    unsigned image_usage { Attachment };
};

enum class TextureRequestKind
{
    Imported,
    RenderTarget,
    RenderTargetMsaa,
    DepthAttachment,
};

struct TextureRequest {
    TextureRequestKind                 kind { TextureRequestKind::Imported };
    std::string                        name;
    std::optional<RenderTextureDescId> imported_texture;
    std::optional<TextureKey>          cache_key;
    bool                               persist { false };
};

struct TextureBindingRequest {
    std::string                   name;
    std::optional<TextureRequest> request;

    bool empty() const { return name.empty(); }
};

inline bool SameTextureSample(const TextureSample& lhs, const TextureSample& rhs) {
    return lhs.wrapS == rhs.wrapS && lhs.wrapT == rhs.wrapT && lhs.magFilter == rhs.magFilter &&
           lhs.minFilter == rhs.minFilter;
}

inline bool SameTextureKey(const TextureKey& lhs, const TextureKey& rhs) {
    return lhs.width == rhs.width && lhs.height == rhs.height &&
           lhs.format == rhs.format && SameTextureSample(lhs.sample, rhs.sample) &&
           lhs.mipmap_level == rhs.mipmap_level && lhs.samples == rhs.samples &&
           lhs.image_usage == rhs.image_usage;
}

inline bool SameRenderTextureDescId(const RenderTextureDescId& lhs,
                                    const RenderTextureDescId& rhs) {
    return lhs.index == rhs.index && lhs.generation == rhs.generation;
}

inline bool SameTextureRequest(const TextureRequest& lhs, const TextureRequest& rhs) {
    if (lhs.kind != rhs.kind || lhs.name != rhs.name || lhs.persist != rhs.persist) return false;
    if (lhs.imported_texture.has_value() != rhs.imported_texture.has_value()) return false;
    if (lhs.imported_texture.has_value() &&
        ! SameRenderTextureDescId(*lhs.imported_texture, *rhs.imported_texture))
        return false;
    if (lhs.cache_key.has_value() != rhs.cache_key.has_value()) return false;
    if (lhs.cache_key.has_value() && ! SameTextureKey(*lhs.cache_key, *rhs.cache_key)) return false;
    return true;
}

inline bool SameTextureRequest(const std::optional<TextureRequest>& lhs,
                               const std::optional<TextureRequest>& rhs) {
    if (lhs.has_value() != rhs.has_value()) return false;
    return ! lhs.has_value() || SameTextureRequest(*lhs, *rhs);
}

inline bool SameTextureBindingRequest(const TextureBindingRequest& lhs,
                                      const TextureBindingRequest& rhs) {
    return lhs.name == rhs.name && SameTextureRequest(lhs.request, rhs.request);
}

inline bool SetTextureRequestIfChanged(std::optional<TextureRequest>& target,
                                       std::optional<TextureRequest>  request) {
    if (SameTextureRequest(target, request)) return false;
    target = std::move(request);
    return true;
}

inline unsigned TextureSampleCount(unsigned samples) {
    return samples == 2 || samples == 4 || samples == 8 ? samples : 1;
}

inline sr::TextureFormat RenderTargetColorFormat(const sr::SceneRenderTarget& rt) {
    return rt.hdr_format ? sr::TextureFormat::RGBA16F : sr::TextureFormat::RGBA8;
}

inline unsigned RenderTargetImageUsage(const sr::SceneRenderTarget& rt) {
    return Sampled | Attachment |
           (rt.transfer_source ? CopySource : 0u) |
           (rt.transfer_destination ? CopyDestination : 0u);
}

inline TextureKey RenderTargetTextureKey(sr::SceneRenderTarget rt) {
    return TextureKey {
        .width        = rt.PhysicalWidth(),
        .height       = rt.PhysicalHeight(),
        .format       = RenderTargetColorFormat(rt),
        .sample       = rt.sample,
        .mipmap_level = rt.mipmap_level,
        .image_usage  = RenderTargetImageUsage(rt),
    };
}

inline TextureKey MsaaTextureKey(sr::SceneRenderTarget rt, unsigned samples) {
    auto key    = RenderTargetTextureKey(rt);
    key.samples = samples;
    key.mipmap_level = 1;
    key.image_usage = Attachment;
    return key;
}

inline TextureKey DepthTextureKey(sr::SceneRenderTarget rt) {
    return TextureKey {
        .width        = rt.PhysicalWidth(),
        .height       = rt.PhysicalHeight(),
        .format       = sr::TextureFormat::D32F,
        .sample       = rt.sample,
        .mipmap_level = 1,
        .samples      = TextureSampleCount(rt.sample_count),
    };
}

inline TextureRequest
MakeImportedTextureRequest(std::string_view                   name,
                           std::optional<RenderTextureDescId> texture = std::nullopt) {
    return TextureRequest { .kind             = TextureRequestKind::Imported,
                            .name             = std::string(name),
                            .imported_texture = texture };
}

inline TextureRequest MakeRenderTargetTextureRequest(std::string_view         name,
                                                     const SceneRenderTarget& rt) {
    return TextureRequest { .kind      = TextureRequestKind::RenderTarget,
                            .name      = std::string(name),
                            .cache_key = RenderTargetTextureKey(rt),
                            .persist   = ! rt.allowReuse };
}

inline TextureRequest MakeMsaaTextureRequest(std::string_view name, const SceneRenderTarget& rt,
                                             unsigned samples) {
    return TextureRequest { .kind      = TextureRequestKind::RenderTargetMsaa,
                            .name      = std::string(name),
                            .cache_key = MsaaTextureKey(rt, samples),
                            .persist   = true };
}

inline TextureRequest MakeDepthTextureRequest(std::string_view name, const SceneRenderTarget& rt) {
    return TextureRequest { .kind      = TextureRequestKind::DepthAttachment,
                            .name      = std::string(name),
                            .cache_key = DepthTextureKey(rt),
                            .persist   = ! rt.allowReuse };
}

inline std::optional<std::string>
ResolveImportedTextureName(const RenderSceneSnapshot& render_scene, const TextureRequest& request) {
    if (request.kind != TextureRequestKind::Imported) return std::nullopt;

    const RenderTextureDescRecord* record { nullptr };
    if (request.imported_texture.has_value()) {
        record = render_scene.textureDesc(*request.imported_texture);
    }
    if (record == nullptr) {
        if (auto id = render_scene.textureDescId(request.name)) {
            record = render_scene.textureDesc(*id);
        }
    }
    if (record == nullptr) return std::nullopt;
    if (! record->desc.url.empty()) return record->desc.url;
    return record->key;
}

inline std::shared_ptr<Image> MakeMissingTexturePlaceholder(std::string_view key) {
    constexpr i32 size = 2;
    auto image         = std::make_shared<Image>();
    image->key         = std::string(key);
    image->header.width         = size;
    image->header.height        = size;
    image->header.mapWidth      = size;
    image->header.mapHeight     = size;
    image->header.format        = TextureFormat::RGBA8;
    image->header.type          = ImageType::PNG;
    image->header.count         = 1;
    image->header.sample        = TextureSample { TextureWrap::CLAMP_TO_EDGE,
                                                   TextureWrap::CLAMP_TO_EDGE,
                                                   TextureFilter::LINEAR,
                                                   TextureFilter::LINEAR };
    image->header.mipmap_pow2   = true;
    image->header.mipmap_larger = false;
    image->slots.resize(1);
    auto& slot  = image->slots[0];
    slot.width  = size;
    slot.height = size;
    slot.mipmaps.resize(1);
    auto& mipmap  = slot.mipmaps[0];
    mipmap.width  = size;
    mipmap.height = size;
    mipmap.size   = size * size * 4;
    auto* pixels  = new uint8_t[static_cast<std::size_t>(mipmap.size)];
    for (i32 i = 0; i < size * size; ++i) {
        pixels[i * 4 + 0] = 0xFF;
        pixels[i * 4 + 1] = 0x00;
        pixels[i * 4 + 2] = 0xFF;
        pixels[i * 4 + 3] = 0xFF;
    }
    mipmap.data = ImageDataPtr(pixels, [](uint8_t* data) {
        delete[] data;
    });
    return image;
}

class ImportedTextureProvider {
public:
    ImportedTextureProvider()          = default;
    virtual ~ImportedTextureProvider() = default;

    virtual std::string ResolveImportedTextureKey(const TextureRequest&) const = 0;
    virtual std::shared_ptr<Image> ParseImportedTexture(const TextureRequest&) const = 0;
    virtual std::shared_ptr<VideoPlaybackState>
    ResolveVideoPlayback(const TextureRequest&) const = 0;
};

class SnapshotImportedTextureProvider : public ImportedTextureProvider {
public:
    SnapshotImportedTextureProvider(const RenderSceneSnapshot& render_scene,
                                    IImageParser*              image_parser)
        : m_render_scene(&render_scene), m_image_parser(image_parser) {}

    std::string ResolveImportedTextureKey(const TextureRequest& request) const override {
        return ResolveImportedTextureName(*m_render_scene, request).value_or(request.name);
    }

    std::shared_ptr<Image> ParseImportedTexture(const TextureRequest& request) const override {
        if (m_image_parser == nullptr) return nullptr;
        auto key = ResolveImportedTextureKey(request);
        if (! m_image_parser->Contains(key)) {
            rstd_warn("texture \"{}\" not found, using placeholder", key);
            return MakeMissingTexturePlaceholder(key);
        }
        return m_image_parser->Parse(key);
    }

    std::shared_ptr<VideoPlaybackState>
    ResolveVideoPlayback(const TextureRequest& request) const override {
        const RenderTextureDescRecord* record { nullptr };
        if (request.imported_texture.has_value()) {
            record = m_render_scene->textureDesc(*request.imported_texture);
        }
        if (record == nullptr) {
            if (auto id = m_render_scene->textureDescId(request.name)) {
                record = m_render_scene->textureDesc(*id);
            }
        }
        return record != nullptr ? record->video_control : nullptr;
    }

private:
    const RenderSceneSnapshot* m_render_scene { nullptr };
    IImageParser*              m_image_parser { nullptr };
};

}
