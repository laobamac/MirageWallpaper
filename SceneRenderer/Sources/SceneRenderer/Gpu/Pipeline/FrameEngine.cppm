//
//  FrameEngine.cppm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

export module sr.render;
import sr.types;
import rstd.cppstd;
import sr.scene;

import sr.rgraph;

export import :pass;
export import :resource;
export import :pass_common;
export import :copy_pass;
export import :custom_shader_pass;

export import :output;

export namespace sr
{
std::unique_ptr<rg::RenderGraph> sceneToRenderGraph(Scene&);
std::unique_ptr<rg::RenderGraph> sceneToRenderGraph(Scene&, const RenderSceneSnapshot&);

namespace render
{

enum class RenderGraphResourceRetention
{
    KeepSceneTextures,
    ReleaseSceneTextures,
};

struct PreparedPassDiagnostic {
    bool                                      frame_pass { false };
    std::optional<rg::NodeID>                 graph_node;
    std::string                               pass_name;
    std::optional<rg::PassNode::Type>         pass_type;
    std::optional<RenderItemId>               render_item;
    PassInvalidationFlags                     invalidation_flags { PassInvalidationNone };
    bool pipeline_cache_hit {};
    bool merged {};
    unsigned samples { 1 };
    std::vector<std::string>                  release_textures;
    std::vector<PassTextureRequestDiagnostic> texture_requests;
    bool                                      prepared { false };
};

void UpdateCameraFillModeForExtent(Scene&, sr::FillMode, unsigned width, unsigned height);
std::array<bool, 2> UpdateCameraPositionForExtent(Scene&, sr::FillMode, WallpaperPosition,
                                                 unsigned width, unsigned height);
std::array<i32, 2> ProjectedLayerPhysicalExtent(Scene&, SceneNode&, unsigned width, unsigned height);

class FrameEngine {
public:
    FrameEngine();
    ~FrameEngine();

    bool init(RenderInitInfo);
    void destroy();
    bool drawFrame(Scene&, double dt = 0, std::shared_ptr<void> target = {},
                   std::function<void(bool)> completed = {});
    void flushPendingFrame();
    bool replayFrame(FramePixels);
    bool waitingForDrawable() const;
    void requestReadback(FramePixels);
    bool resize(uint32_t width, uint32_t height);
    bool failed() const;
    bool readyToDraw() const;
    void clearLastRenderGraph(RenderGraphResourceRetention);
    void compileRenderGraph(Scene&, rg::RenderGraph&, const RenderSceneSnapshot&);
    void refreshPreparedResources(Scene&, const RenderSceneSnapshot&);
    bool acceptsShader(Scene&, const SceneMaterial&, const SceneShader&);
    bool refreshPreparedMaterial(Scene&, const RenderSceneSnapshot&, SceneMaterialId,
                                 PassInvalidationFlags);
    bool refreshPreparedMaterialTextures(Scene&, const RenderSceneSnapshot&, SceneMaterialId);
    bool refreshPreparedMaterialTextures(Scene&, const RenderSceneSnapshot&,
                                         std::span<const SceneMaterialId>);
    void refreshPreparedMesh(Scene&, const RenderSceneSnapshot&, SceneMeshId, PassInvalidationFlags);
    std::vector<PreparedPassDiagnostic> preparedPassDiagnostics() const;
    void UpdateCameraFillMode(Scene&, sr::FillMode);
    std::array<bool, 2> UpdateCameraPosition(Scene&, sr::FillMode, WallpaperPosition);

private:
    struct Impl;
    std::unique_ptr<Impl> pImpl;
};

}
}
