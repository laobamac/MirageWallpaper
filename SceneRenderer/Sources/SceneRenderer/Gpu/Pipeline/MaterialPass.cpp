module;

#include <rstd/macro.hpp>
module sr.render;
import sr.spec_texs;
import sr.core;
import rstd.log;
import rstd.cppstd;
import sr.scene;

using namespace sr::render;

CustomShaderPass::CustomShaderPass(const Desc& desc): m_desc(desc) {}
CustomShaderPass::~CustomShaderPass() = default;

namespace
{
std::optional<TextureRequest> TextureRequestFromScene(sr::Scene& scene, std::string_view name) {
    if (name.empty()) return std::nullopt;
    if (! sr::IsSpecTex(name)) return MakeImportedTextureRequest(name);
    auto it = scene.renderTargets.find(std::string(name));
    if (it == scene.renderTargets.end()) return std::nullopt;
    return MakeRenderTargetTextureRequest(name, it->second);
}

} // namespace

PassInvalidationFlags CustomShaderPass::finalizeResourceRequests(Scene& scene) {
    PassInvalidationFlags flags = PassInvalidationNone;
    for (auto& binding : m_desc.texture_bindings) {
        if (binding.name.empty() || ! IsSpecTex(binding.name)) continue;
        if (SetTextureRequestIfChanged(binding.request,
                                       TextureRequestFromScene(scene, binding.name))) {
            flags |= ToPassInvalidationFlags(PassInvalidation::Resources);
        }
    }

    if (! m_desc.output.empty() && IsSpecTex(m_desc.output)) {
        if (auto it = scene.renderTargets.find(m_desc.output); it != scene.renderTargets.end()) {
            auto& rt             = it->second;
            auto  output_request = MakeRenderTargetTextureRequest(m_desc.output, rt);
            if (SetTextureRequestIfChanged(m_desc.output_request, std::move(output_request))) {
                flags |= ToPassInvalidationFlags(PassInvalidation::Resources) |
                         ToPassInvalidationFlags(PassInvalidation::Attachments);
            }

            auto samples = TextureSampleCount(rt.sample_count);
            if (m_desc.samples != samples) {
                m_desc.samples = samples;
                flags |= PassInvalidationAll;
            }

            std::optional<TextureRequest> msaa_request;
            if (samples != 1u) {
                auto twin_name = MsaaTwinName(m_desc.output, samples);
                msaa_request   = MakeMsaaTextureRequest(twin_name, rt, samples);
            }
            if (SetTextureRequestIfChanged(m_desc.output_msaa_request, std::move(msaa_request))) {
                flags |= ToPassInvalidationFlags(PassInvalidation::Resources) |
                         ToPassInvalidationFlags(PassInvalidation::Attachments);
            }

            bool has_depth_attachment = false;
            if (m_desc.node != nullptr && m_desc.node->Mesh() != nullptr) {
                auto& mesh = *m_desc.node->Mesh();
                if (m_desc.submesh_index < mesh.Submeshes().size()) {
                    const auto& submesh = mesh.Submeshes()[m_desc.submesh_index];
                    const auto& slots   = mesh.MaterialSlots();
                    if (submesh.material_slot < slots.size() && slots[submesh.material_slot]) {
                        has_depth_attachment =
                            rt.withDepth && UsesDepthAttachment(*slots[submesh.material_slot]);
                    }
                }
            }
            if (m_desc.has_depth_attachment != has_depth_attachment) {
                m_desc.has_depth_attachment = has_depth_attachment;
                flags |= PassInvalidationAll;
            }

            std::optional<TextureRequest> depth_request;
            if (has_depth_attachment) {
                depth_request = MakeDepthTextureRequest(m_desc.output + "::depth", rt);
            }
            if (SetTextureRequestIfChanged(m_desc.depth_request, std::move(depth_request))) {
                flags |= ToPassInvalidationFlags(PassInvalidation::Resources) |
                         ToPassInvalidationFlags(PassInvalidation::Attachments);
            }
        }
    }
    return flags;
}

std::optional<sr::RenderItemId> CustomShaderPass::renderItemId() const {
    return m_desc.render_item;
}

std::optional<sr::SceneDrawItemId> CustomShaderPass::sceneDrawItemId() const {
    return m_desc.draw_item;
}

std::vector<PassTextureRequestDiagnostic> CustomShaderPass::textureRequestDiagnostics() const {
    std::vector<PassTextureRequestDiagnostic> out;
    out.reserve(m_desc.texture_bindings.size() + 3);
    for (std::size_t i = 0; i < m_desc.texture_bindings.size(); ++i) {
        const auto& binding = m_desc.texture_bindings[i];
        if (binding.name.empty() && ! binding.request.has_value()) continue;
        out.push_back(PassTextureRequestDiagnostic {
            .role    = "sampled",
            .slot    = static_cast<uint32_t>(i),
            .name    = binding.name,
            .request = binding.request,
        });
    }
    if (! m_desc.output.empty() || m_desc.output_request.has_value()) {
        out.push_back(PassTextureRequestDiagnostic {
            .role    = "output",
            .name    = m_desc.output,
            .request = m_desc.output_request,
        });
    }
    if (m_desc.output_msaa_request.has_value()) {
        out.push_back(PassTextureRequestDiagnostic {
            .role    = "output-msaa",
            .name    = m_desc.output_msaa_request->name,
            .request = m_desc.output_msaa_request,
        });
    }
    if (m_desc.depth_request.has_value()) {
        out.push_back(PassTextureRequestDiagnostic {
            .role    = "depth",
            .name    = m_desc.depth_request->name,
            .request = m_desc.depth_request,
        });
    }
    return out;
}

MaterialTextureBindingRefresh
CustomShaderPass::refreshMaterialTextureBindings(const RenderSceneSnapshot& render_scene) {
    MaterialTextureBindingRefresh result;
    if (m_desc.node == nullptr || m_desc.node->Mesh() == nullptr) return result;

    auto& mesh = *m_desc.node->Mesh();
    if (m_desc.submesh_index >= mesh.Submeshes().size()) return result;
    const auto& submesh = mesh.Submeshes()[m_desc.submesh_index];
    const auto& slots   = mesh.MaterialSlots();
    if (submesh.material_slot >= slots.size() || ! slots[submesh.material_slot]) return result;

    const auto& textures = slots[submesh.material_slot]->textures;
    if (textures.size() != m_desc.texture_bindings.size()) {
        result.requires_graph_rebuild = true;
        return result;
    }

    for (usize i = 0; i < textures.size(); ++i) {
        const auto& next = textures[i];
        const auto& old  = m_desc.texture_bindings[i];
        if (! CanRefreshSceneMaterialTextureBinding(old.name, next, m_desc.output)) {
            result.requires_graph_rebuild = true;
            return result;
        }
    }

    for (usize i = 0; i < textures.size(); ++i) {
        const auto& next     = textures[i];
        auto&       old      = m_desc.texture_bindings[i];
        auto        next_dep = ClassifySceneMaterialTexture(next);
        if (old.name == next && ! IsLocalSceneMaterialTextureDependency(next_dep)) continue;

        TextureBindingRequest binding;
        if (! next.empty()) {
            binding.name    = next;
            binding.request = MakeImportedTextureRequest(next, render_scene.textureDescId(next));
        }

        if (! SameTextureBindingRequest(old, binding)) {
            old = std::move(binding);
            result.invalidation_flags |= ToPassInvalidationFlags(PassInvalidation::Resources);
        }

        if (next.empty()) {
            m_desc.sprites_map.erase(i);
            continue;
        }

        auto  texture_id = render_scene.textureDescId(next);
        auto* texture    = texture_id.has_value() ? render_scene.textureDesc(*texture_id) : nullptr;
        if (texture != nullptr && texture->desc.isSprite) {
            m_desc.sprites_map[i] = texture->desc.spriteAnim;
        } else {
            m_desc.sprites_map.erase(i);
        }
    }

    return result;
}

bool CustomShaderPass::setTextureBinding(uint32_t index, TextureBindingRequest binding) {
    if (index >= m_desc.texture_bindings.size()) return false;
    m_desc.texture_bindings[index] = std::move(binding);
    return true;
}
