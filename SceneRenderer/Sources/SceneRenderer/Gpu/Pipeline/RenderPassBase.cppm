module;

#include "FrameGraph/Pass.hpp"

export module sr.render:pass;
import rstd.cppstd;
import sr.scene;

import :resource;

export namespace sr
{

namespace render
{

using PassInvalidationFlags = uint32_t;

enum class PassInvalidation : PassInvalidationFlags
{
    Resources   = 1u << 0u,
    Pipeline    = 1u << 1u,
    Attachments = 1u << 2u,
};

inline constexpr PassInvalidationFlags PassInvalidationNone { 0u };
inline constexpr PassInvalidationFlags PassInvalidationAll {
    static_cast<PassInvalidationFlags>(PassInvalidation::Resources) |
        static_cast<PassInvalidationFlags>(PassInvalidation::Pipeline) |
        static_cast<PassInvalidationFlags>(PassInvalidation::Attachments),
};

inline constexpr PassInvalidationFlags ToPassInvalidationFlags(PassInvalidation invalidation) {
    return static_cast<PassInvalidationFlags>(invalidation);
}

struct MaterialTextureBindingRefresh {
    PassInvalidationFlags invalidation_flags { PassInvalidationNone };
    bool                  requires_graph_rebuild { false };
};

struct PassTextureRequestDiagnostic {
    std::string                   role;
    uint32_t                      slot { 0 };
    std::string                   name;
    std::optional<TextureRequest> request;
};

class RenderPass : public rg::Pass {
public:
    virtual PassInvalidationFlags finalizeResourceRequests(Scene&) = 0;
    virtual std::optional<RenderItemId> renderItemId() const { return std::nullopt; }
    virtual std::optional<SceneDrawItemId> sceneDrawItemId() const { return std::nullopt; }
    virtual std::vector<PassTextureRequestDiagnostic> textureRequestDiagnostics() const = 0;
    virtual MaterialTextureBindingRefresh
    refreshMaterialTextureBindings(const RenderSceneSnapshot&) { return {}; }
    virtual bool setTextureBinding(uint32_t, TextureBindingRequest) { return false; }
};
}
}
