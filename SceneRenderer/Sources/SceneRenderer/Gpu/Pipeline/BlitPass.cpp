module;

#include <rstd/macro.hpp>
module sr.render;
import sr.spec_texs;
import sr.core;
import rstd.log;
import rstd.cppstd;
import sr.scene;

using namespace sr::render;

CopyPass::CopyPass(const Desc& desc): m_desc(desc) {}

CopyPass::~CopyPass() {};

PassInvalidationFlags CopyPass::finalizeResourceRequests(Scene& scene) {
    PassInvalidationFlags flags = PassInvalidationNone;
    ensureDestinationRenderTarget(scene);
    auto refresh                = [&scene](std::string_view name) -> std::optional<TextureRequest> {
        if (name.empty() || ! IsSpecTex(name)) return std::nullopt;
        auto it = scene.renderTargets.find(std::string(name));
        if (it == scene.renderTargets.end()) return std::nullopt;
        return MakeRenderTargetTextureRequest(name, it->second);
    };

    if (auto request = refresh(m_desc.src);
        request && SetTextureRequestIfChanged(m_desc.src_request, std::move(request))) {
        flags |= ToPassInvalidationFlags(PassInvalidation::Resources);
    }
    auto dst_request = refresh(m_desc.dst);
    if (m_desc.dst_matches_src && m_desc.src_request) {
        dst_request          = *m_desc.src_request;
        dst_request->name    = m_desc.dst;
        dst_request->persist = false;
        if (dst_request->cache_key && scene.renderTargets.contains(m_desc.dst))
            dst_request->cache_key->image_usage =
                RenderTargetImageUsage(scene.renderTargets.at(m_desc.dst));
    }
    if (dst_request && SetTextureRequestIfChanged(m_desc.dst_request, std::move(dst_request))) {
        flags |= ToPassInvalidationFlags(PassInvalidation::Resources);
    }
    return flags;
}

std::vector<PassTextureRequestDiagnostic> CopyPass::textureRequestDiagnostics() const {
    return {
        PassTextureRequestDiagnostic {
            .role    = "copy-src",
            .name    = m_desc.src,
            .request = m_desc.src_request,
        },
        PassTextureRequestDiagnostic {
            .role    = "copy-dst",
            .name    = m_desc.dst,
            .request = m_desc.dst_request,
        },
    };
}

void CopyPass::ensureDestinationRenderTarget(Scene& scene) {
    if (m_desc.src.empty() || m_desc.dst.empty()) return;
    if (scene.renderTargets.count(m_desc.dst) != 0) return;
    auto it = scene.renderTargets.find(m_desc.src);
    if (it == scene.renderTargets.end()) return;
    auto rt                         = it->second;
    rt.allowReuse                   = true;
    rt.sample_count                 = 1;
    rt.bind.enable                  = false;
    scene.renderTargets[m_desc.dst] = std::move(rt);
}
