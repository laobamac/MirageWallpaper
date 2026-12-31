module;

export module sr.render:fin_pass;
import sr.spec_texs;
import rstd.cppstd;
import sr.vulkan;
import sr.scene;

import :vulkan_pass;
import :resource;

export namespace sr::vulkan
{

void* ExportCommandQueue(const Device&);

class FinPass : public VulkanPass {
public:
    struct Desc {
        std::string_view result { SpecTex_Default };
        std::optional<TextureRequest> result_request;
    };

    explicit FinPass(const Desc&);
    void* texture() const { return m_texture; }
    bool setResultRequest(std::optional<TextureRequest>);
    std::vector<PassTextureRequestDiagnostic> textureRequestDiagnostics() const override;
    void prepare(Scene&, const Device&, RenderingResources&) override;
    void execute(const Device&, RenderingResources&) override {}
    void destory(const Device&, RenderingResources&) override;

private:
    Desc m_desc;
    void* m_texture {};
};

} // namespace sr::vulkan
