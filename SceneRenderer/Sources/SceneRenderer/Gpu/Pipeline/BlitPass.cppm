module;

export module sr.render:copy_pass;
import rstd.cppstd;
import sr.scene;

import :pass;
import :resource;

export namespace sr::render
{

class CopyPass : public RenderPass {
public:
    struct Desc {
        std::string                   src;
        std::string                   dst;
        std::optional<TextureRequest> src_request;
        std::optional<TextureRequest> dst_request;
        // A snapshot copy with an implicit destination must use the exact
        // source allocation description.  Re-resolving it from the generated
        // destination name can otherwise select a different dynamic target.
        bool                          dst_matches_src { false };
    };

    const Desc& desc() const { return m_desc; }
    CopyPass(const Desc&);
    virtual ~CopyPass();

    PassInvalidationFlags                     finalizeResourceRequests(Scene&) override;
    std::vector<PassTextureRequestDiagnostic> textureRequestDiagnostics() const override;

private:
    void ensureDestinationRenderTarget(Scene&);

    Desc m_desc;
};

} // namespace sr::render
