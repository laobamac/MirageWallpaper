module;

export module sr.render:custom_shader_pass;
import sr.core;
import rstd.cppstd;
import sr.scene;

import :pass;
import :resource;

export namespace sr::render
{

class CustomShaderPass : public RenderPass {
public:
    struct Desc {
        // in
        SceneNode*      node { nullptr };
        SceneDrawItemId draw_item;
        RenderItemId    render_item;
        SceneRenderViewKind render_view { SceneRenderViewKind::Primary };
        SceneRenderAlphaMode alpha_mode { SceneRenderAlphaMode::Composite };
        SceneCamera* camera_override { nullptr };
        bool                 hide_when_node_invisible { false };
        bool                 clear_only { false };
        // Which submesh of node->Mesh() this pass renders. SceneToRenderGraph
        // emits one pass per (node, submesh).
        uint32_t                           submesh_index { 0 };
        std::vector<TextureBindingRequest> texture_bindings;
        std::string                        output;
        std::optional<TextureRequest>      output_request;
        std::optional<TextureRequest>      output_msaa_request;
        std::optional<TextureRequest>      depth_request;
        sprite_map_t                       sprites_map;

        unsigned samples { 1 };
        bool has_depth_attachment { false };
        bool clear_output { false };
        bool transparent_clear { false };
        bool clear_depth { false };
        bool preserve_output { false };
    };

    CustomShaderPass(const Desc&);
    virtual ~CustomShaderPass();

    PassInvalidationFlags                     finalizeResourceRequests(Scene&) override;
    std::optional<RenderItemId>               renderItemId() const override;
    std::optional<SceneDrawItemId>            sceneDrawItemId() const override;
    std::vector<PassTextureRequestDiagnostic> textureRequestDiagnostics() const override;
    MaterialTextureBindingRefresh
         refreshMaterialTextureBindings(const RenderSceneSnapshot&) override;
    bool setTextureBinding(uint32_t index, TextureBindingRequest binding) override;

    Desc& desc() noexcept { return m_desc; }
    const Desc& desc() const noexcept { return m_desc; }

private:
    Desc m_desc;
};

} // namespace sr::render
