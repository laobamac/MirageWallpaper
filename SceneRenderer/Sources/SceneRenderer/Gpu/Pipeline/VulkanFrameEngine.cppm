module;

export module sr.render;
import sr.types;
import rstd.cppstd;
import sr.vulkan;
import sr.scene;

import sr.rgraph;

export import :vulkan_pass;
export import :shader_reflection_cache;
export import :resource;
export import :buffer_resolver;
export import :pass_common;
export import :copy_pass;
export import :custom_shader_pass;
export import :fin_pass;
export import :pre_pass;

export import :output;

export namespace sr
{
std::unique_ptr<rg::RenderGraph> sceneToRenderGraph(Scene&);
std::unique_ptr<rg::RenderGraph> sceneToRenderGraph(Scene&, const RenderSceneSnapshot&);

namespace vulkan
{

class FinPass;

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
    std::optional<PipelineCacheKey>           pipeline_cache_key;
    bool                                      pipeline_cache_hit { false };
    uint64_t                                  pipeline_cache_observed_count { 0 };
    std::optional<RenderPassCacheKey>         render_pass_cache_key;
    bool                                      render_pass_cache_hit { false };
    uint64_t                                  render_pass_cache_observed_count { 0 };
    std::optional<FramebufferCacheKey>        framebuffer_cache_key;
    bool                                      framebuffer_cache_hit { false };
    uint64_t                                  framebuffer_cache_observed_count { 0 };
    std::vector<std::string>                  release_textures;
    std::vector<PassTextureRequestDiagnostic> texture_requests;
    bool                                      prepared { false };
};

void UpdateCameraFillModeForExtent(Scene&, sr::FillMode, unsigned width, unsigned height);
std::array<bool, 2> UpdateCameraPositionForExtent(Scene&, sr::FillMode, WallpaperPosition,
                                                 unsigned width, unsigned height);
std::array<i32, 2> ProjectedLayerPhysicalExtent(Scene&, SceneNode&, unsigned width, unsigned height);

class VulkanRender {
public:
    VulkanRender();
    ~VulkanRender();

    bool init(RenderInitInfo);

    void destroy();

    bool drawFrame(Scene&, double dt = 0, std::shared_ptr<void> target = {},
                   std::function<void(bool)> completed = {});
    bool replayFrame(FramePixels);
    bool waitingForDrawable() const;
    void requestReadback(FramePixels);
    bool resize(uint32_t width, uint32_t height);
    bool acceptsShader(Scene&, const SceneMaterial&, const SceneShader&);
    void flushPendingFrame();

    void clearLastRenderGraph(
        RenderGraphResourceRetention retention = RenderGraphResourceRetention::KeepSceneTextures);
    void compileRenderGraph(Scene&, rg::RenderGraph&);
    void compileRenderGraph(Scene&, rg::RenderGraph&, const RenderSceneSnapshot&);
    void refreshPreparedResources(Scene&);
    void refreshPreparedResources(Scene&, const RenderSceneSnapshot&);
    void invalidatePreparedRenderItems(std::span<const RenderItemId>, PassInvalidationFlags);
    void refreshPreparedRenderItems(Scene&, const RenderSceneSnapshot&,
                                    std::span<const RenderItemId>, PassInvalidationFlags);
    bool refreshPreparedMaterial(Scene&, const RenderSceneSnapshot&, SceneMaterialId,
                                 PassInvalidationFlags);
    bool refreshPreparedMaterialTextures(Scene&, const RenderSceneSnapshot&, SceneMaterialId);
    bool refreshPreparedMaterialTextures(Scene&, const RenderSceneSnapshot&,
                                         std::span<const SceneMaterialId>);
    void refreshPreparedMesh(Scene&, const RenderSceneSnapshot&, SceneMeshId,
                             PassInvalidationFlags);
    std::vector<PreparedPassDiagnostic> preparedPassDiagnostics() const;
    // Free unreferenced MeshCache entries. Call when the scene set changes
    // (RenderSetScene); skip for swapchain-only rebuilds where the same
    // SceneMesh set survives.
    void evictUnusedMeshes();
    void UpdateCameraFillMode(Scene&, sr::FillMode);
    std::array<bool, 2> UpdateCameraPosition(Scene&, sr::FillMode, WallpaperPosition);

    bool         inited() const;
    bool         failed() const;
    // Called on the render thread after compileRenderGraph; unlike inited(),
    // this includes successful render-program preparation.
    bool         readyToDraw() const;

    /* Tick all registered video-tex decoders. No-op when no scene
     * texture has been recognised as a VIDEO container. Invoked from
     * SceneWallpaper's per-frame RenderDraw handler. */
    void pumpVideoTextures(double dt_seconds);

    /* For every FontFace in scene.font_cache with non-empty DirtyRects,
     * coalesce to one AABB and vkCmdCopyBufferToImage into the face's
     * atlas VkImage. Skips faces whose VkImage hasn't been created yet
     * (CreateTex runs lazily on first material bind — those pixels reach
     * the GPU through the aliased Image::mip.data instead). Clears each
     * face's dirty_rects regardless. */
    void pumpFontAtlases(Scene& scene);

private:
    struct Impl;
    std::unique_ptr<Impl> pImpl;
};

using FrameEngine = VulkanRender;
using RenderPass = VulkanPass;

} // namespace vulkan

namespace render = vulkan;
} // namespace sr
