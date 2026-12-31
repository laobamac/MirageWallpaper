module;
#include <rstd/macro.hpp>

#include "vvk/macros.hpp"
#include "MetalDevice.hpp"

#include <atomic>
#include <cmath>
#include <cstring>
#include <fstream>
#include <filesystem>
#include <iomanip>
#include "vk_mem_alloc.h"
#include <unistd.h>
#include <vulkan/vulkan.h>

module sr.render;
import sr.core;
import sr.types;
import rstd.log;
import rstd.cppstd;
import sr.vulkan;
import sr.utils;
import sr.scene;
import sr.spec_texs;
import sr.text;
import eigen;

import sr.rgraph;

using namespace sr::vulkan;

namespace gpu = mirage::metal;

constexpr uint64_t             vk_wait_time { 10u * 1000u * 1000000u };
constexpr uint32_t             vk_upload_command_num { 3 };
constexpr uint32_t             vk_command_num { vk_upload_command_num + 1 };
constexpr VkDeviceSize         vk_mesh_upload_chunk_size { 8u * 1024u * 1024u };
constexpr VkPipelineStageFlags vk_upload_wait_stages { VK_PIPELINE_STAGE_VERTEX_INPUT_BIT |
                                                       VK_PIPELINE_STAGE_VERTEX_SHADER_BIT |
                                                       VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT };

bool SameRenderItemId(sr::RenderItemId lhs, sr::RenderItemId rhs) {
    return lhs.index == rhs.index && lhs.generation == rhs.generation;
}

void PushUniqueRenderItem(std::vector<sr::RenderItemId>& items, sr::RenderItemId id) {
    auto it = std::find_if(items.begin(), items.end(), [id](auto existing) {
        return SameRenderItemId(existing, id);
    });
    if (it == items.end()) items.push_back(id);
}

std::vector<sr::RenderItemId>
RenderItemsForMaterials(const sr::RenderSceneSnapshot&       render_scene,
                        std::span<const sr::SceneMaterialId> materials) {
    std::vector<sr::RenderItemId> render_items;
    for (auto material : materials) {
        for (auto item : render_scene.renderItemsFor(material)) {
            PushUniqueRenderItem(render_items, item);
        }
    }
    return render_items;
}

constexpr std::array base_inst_exts {
    Extension { false, VK_KHR_GET_PHYSICAL_DEVICE_PROPERTIES_2_EXTENSION_NAME },
    Extension { false, VK_KHR_EXTERNAL_MEMORY_CAPABILITIES_EXTENSION_NAME },
    Extension { false, VK_KHR_EXTERNAL_SEMAPHORE_CAPABILITIES_EXTENSION_NAME },
    Extension { false, VK_KHR_EXTERNAL_FENCE_CAPABILITIES_EXTENSION_NAME },
};
constexpr std::array base_device_exts {
    Extension { false, VK_EXT_MEMORY_BUDGET_EXTENSION_NAME },
    Extension { true, VK_KHR_PUSH_DESCRIPTOR_EXTENSION_NAME },
    Extension { true, "VK_KHR_portability_subset" },
    Extension { true, "VK_EXT_metal_objects" },
    Extension { true, VK_KHR_TIMELINE_SEMAPHORE_EXTENSION_NAME },
    Extension { false, VK_KHR_SYNCHRONIZATION_2_EXTENSION_NAME },
};

struct RenderProgram {
    enum class PreparedPassKind
    {
        Graph,
        Frame,
    };

    struct PreparedPassRecord {
        PreparedPassKind                       kind { PreparedPassKind::Graph };
        std::optional<sr::rg::NodeID>         graph_node;
        std::string                            pass_name;
        std::optional<sr::rg::PassNode::Type> pass_type;
        VulkanPass*                            pass { nullptr };
        std::vector<std::string>               release_textures;
        PassInvalidationFlags                  invalidation_flags { PassInvalidationNone };

        void applyReleaseTextures() const {
            if (pass == nullptr) return;
            std::vector<std::string_view> views;
            views.reserve(release_textures.size());
            for (const auto& key : release_textures) views.push_back(key);
            pass->addReleaseTexs(views);
        }

        bool invalidated() const { return invalidation_flags != 0; }

        void invalidate(PassInvalidationFlags flags) { invalidation_flags |= flags; }

        void invalidate(PassInvalidation invalidation) {
            invalidate(ToPassInvalidationFlags(invalidation));
        }

        void invalidateResources() { invalidate(PassInvalidation::Resources); }

        void invalidatePipeline() { invalidate(PassInvalidation::Pipeline); }

        void invalidateFramebuffer() { invalidate(PassInvalidation::Attachments); }

        void invalidateAll() { invalidate(PassInvalidationAll); }

        void clearInvalidation() { invalidation_flags = PassInvalidationNone; }

        bool needsPrepare() const {
            return pass != nullptr && (! pass->prepared() || invalidated());
        }

        void resetPrepared(const Device& device, RenderingResources& rr) {
            if (pass == nullptr) return;
            if (pass->prepared()) {
                pass->destory(device, rr);
            }
            pass->resetPrepared();
        }

        void prepareIfNeeded(sr::Scene& scene, const Device& device, RenderingResources& rr) {
            if (pass == nullptr) return;
            if (invalidated() && pass->prepared()) {
                resetPrepared(device, rr);
            }
            if (! pass->prepared()) {
                pass->prepare(scene, device, rr);
            }
            if (pass->prepared()) clearInvalidation();
        }
    };

    struct RenderPassScope {
        PreparedPassRecord*              single { nullptr };
        std::vector<PreparedPassRecord*> scoped_passes;
    };

    std::vector<PreparedPassRecord> pass_records;
    std::vector<RenderPassScope>    scopes;
    PrePass*                        frame_prepass { nullptr };
    FinPass*                        frame_finpass { nullptr };
    bool                            loaded { false };

    void clear() {
        scopes.clear();
        pass_records.clear();
        frame_prepass = nullptr;
        frame_finpass = nullptr;
        loaded        = false;
    }

    void buildFromGraph(sr::rg::RenderGraph& graph) {
        auto nodes        = graph.topologicalOrder();
        auto release_keys = graph.getTextureReleaseKeys(nodes);

        clear();
        pass_records.reserve(nodes.size());

        for (std::size_t i = 0; i < nodes.size(); ++i) {
            auto  id   = nodes[i];
            auto* pass = graph.getPass(id);
            rstd_assert(pass != nullptr);
            auto* vpass = static_cast<VulkanPass*>(pass);
            auto  state = graph.passState(id);

            PreparedPassRecord record {
                .kind             = PreparedPassKind::Graph,
                .graph_node       = id,
                .pass_name        = state ? state->name : std::string {},
                .pass_type        = state ? std::optional(state->type) : std::nullopt,
                .pass             = vpass,
                .release_textures = std::move(release_keys[i]),
            };
            record.applyReleaseTextures();
            pass_records.push_back(std::move(record));
        }
    }

    void injectFramePasses(PrePass& prepass, FinPass& finpass) {
        frame_prepass = &prepass;
        frame_finpass = &finpass;
        pass_records.insert(pass_records.begin(),
                            PreparedPassRecord {
                                .kind      = PreparedPassKind::Frame,
                                .pass_name = "frame/pre",
                                .pass      = &prepass,
                            });
        pass_records.push_back(PreparedPassRecord {
            .kind      = PreparedPassKind::Frame,
            .pass_name = "frame/fin",
            .pass      = &finpass,
        });
    }

    std::vector<PreparedPassDiagnostic> diagnostics() const {
        std::vector<PreparedPassDiagnostic> out;
        out.reserve(pass_records.size());
        for (const auto& record : pass_records) {
            out.push_back(PreparedPassDiagnostic {
                .frame_pass         = record.kind == PreparedPassKind::Frame,
                .graph_node         = record.graph_node,
                .pass_name          = record.pass_name,
                .pass_type          = record.pass_type,
                .render_item        = record.pass ? record.pass->renderItemId() : std::nullopt,
                .invalidation_flags = record.invalidation_flags,
                .pipeline_cache_key = record.pass ? record.pass->pipelineCacheKey() : std::nullopt,
                .pipeline_cache_hit = record.pass != nullptr && record.pass->pipelineCacheHit(),
                .pipeline_cache_observed_count =
                    record.pass ? record.pass->pipelineCacheObservedCount() : 0,
                .render_pass_cache_key =
                    record.pass ? record.pass->renderPassCacheKey() : std::nullopt,
                .render_pass_cache_hit =
                    record.pass != nullptr && record.pass->renderPassCacheHit(),
                .render_pass_cache_observed_count =
                    record.pass ? record.pass->renderPassCacheObservedCount() : 0,
                .framebuffer_cache_key =
                    record.pass ? record.pass->framebufferCacheKey() : std::nullopt,
                .framebuffer_cache_hit =
                    record.pass != nullptr && record.pass->framebufferCacheHit(),
                .framebuffer_cache_observed_count =
                    record.pass ? record.pass->framebufferCacheObservedCount() : 0,
                .release_textures = record.release_textures,
                .texture_requests = record.pass ? record.pass->textureRequestDiagnostics()
                                                : std::vector<PassTextureRequestDiagnostic> {},
                .prepared         = record.pass != nullptr && record.pass->prepared(),
            });
        }
        return out;
    }

    PreparedPassRecord* findRecord(VulkanPass* pass) {
        if (pass == nullptr) return nullptr;
        auto it = std::find_if(pass_records.begin(), pass_records.end(), [pass](auto& record) {
            return record.pass == pass;
        });
        return it == pass_records.end() ? nullptr : &*it;
    }

    void invalidatePass(VulkanPass* pass, PassInvalidationFlags flags) {
        if (flags == PassInvalidationNone) return;
        if (auto* record = findRecord(pass)) {
            record->invalidate(flags);
            loaded = false;
        }
    }

    void invalidateRenderItems(std::span<const sr::RenderItemId> render_items,
                               PassInvalidationFlags              flags) {
        if (flags == PassInvalidationNone || render_items.empty()) return;
        for (auto& record : pass_records) {
            if (record.pass == nullptr) continue;
            auto pass_render_item = record.pass->renderItemId();
            if (! pass_render_item.has_value()) continue;
            auto matched = std::any_of(render_items.begin(), render_items.end(), [&](auto id) {
                return SameRenderItemId(*pass_render_item, id);
            });
            if (! matched) continue;
            record.invalidate(flags);
            loaded = false;
        }
    }

    bool refreshMaterialTextureBindings(const sr::RenderSceneSnapshot&       render_scene,
                                        std::span<const sr::SceneDrawItemId> draw_items) {
        if (draw_items.empty()) return false;

        bool requires_graph_rebuild = false;
        for (auto& record : pass_records) {
            if (record.pass == nullptr) continue;
            auto pass_draw_item = record.pass->sceneDrawItemId();
            if (! pass_draw_item.has_value()) continue;
            auto matched = std::any_of(draw_items.begin(), draw_items.end(), [&](auto id) {
                return id.index == pass_draw_item->index && id.generation == pass_draw_item->generation;
            });
            if (! matched) continue;

            auto refresh = record.pass->refreshMaterialTextureBindings(render_scene);
            if (refresh.requires_graph_rebuild) {
                requires_graph_rebuild = true;
            }
            if (refresh.invalidation_flags == PassInvalidationNone) continue;
            record.invalidate(refresh.invalidation_flags);
            loaded = false;
        }
        return requires_graph_rebuild;
    }

    void finalizeRenderTargetSizes(sr::Scene& scene, VkExtent2D extent,
                                   VkExtent2D max_framebuffer_extent,
                                   VkSampleCountFlagBits msaa_samples) {
        for (auto& item : scene.renderTargets) {
            auto& rt = item.second;
            if (rt.bind.enable && rt.bind.screen) {
                if (! rt.bind.name.empty()) {
                    auto camera = scene.cameras.find(rt.bind.name);
                    if (camera != scene.cameras.end() && camera->second) {
                        auto attached = camera->second->GetAttachedNode();
                        if (attached.is_some() && (*attached)->Parent() != nullptr) {
                            const auto projected = ProjectedLayerPhysicalExtent(
                                scene, *(*attached)->Parent(), extent.width, extent.height);
                            rt.width = static_cast<sr::i32>(std::max(
                                1.0, std::round(rt.bind.scale * projected[0])));
                            rt.height = static_cast<sr::i32>(std::max(
                                1.0, std::round(rt.bind.scale * projected[1])));
                            continue;
                        }
                    }
                }
                rt.width  = static_cast<sr::i32>(rt.bind.scale * extent.width);
                rt.height = static_cast<sr::i32>(rt.bind.scale * extent.height);
            }
        }
        for (auto& item : scene.renderTargets) {
            auto& rt = item.second;
            if (rt.bind.screen || ! rt.bind.enable) continue;
            auto bind_rt = scene.renderTargets.find(rt.bind.name);
            if (rt.bind.name.empty() || bind_rt == scene.renderTargets.end()) {
                rstd_error("unknonw render target bind: {}", rt.bind.name);
                continue;
            }
            rt.width  = static_cast<sr::i32>(rt.bind.scale * bind_rt->second.width);
            rt.height = static_cast<sr::i32>(rt.bind.scale * bind_rt->second.height);
        }
        for (auto& item : scene.renderTargets) {
            auto& rt = item.second;
            if (! item.first.empty() && (rt.width <= 0 || rt.height <= 0)) {
                rstd_error("wrong size for render target: {}", item.first);
            }

            const auto physical_width = static_cast<sr::i32>(std::clamp<sr::u32>(
                static_cast<sr::u32>(std::max(rt.width, 1)), 1, max_framebuffer_extent.width));
            const auto physical_height = static_cast<sr::i32>(std::clamp<sr::u32>(
                static_cast<sr::u32>(std::max(rt.height, 1)), 1, max_framebuffer_extent.height));
            const bool physical_size_changed = rt.physical_width != physical_width ||
                                               rt.physical_height != physical_height;
            rt.physical_width  = physical_width;
            rt.physical_height = physical_height;
            if (physical_size_changed &&
                (rt.physical_width != rt.width || rt.physical_height != rt.height)) {
                rstd_warn("clamp render target {} from {}x{} to {}x{}",
                          item.first,
                          rt.width,
                          rt.height,
                          rt.physical_width,
                          rt.physical_height);
            }

            if (rt.has_mipmap) {
                rt.mipmap_level = std::max(3u,
                                           static_cast<unsigned>(std::floor(
                                               std::log2(std::min(rt.physical_width,
                                                                  rt.physical_height))))) -
                                  2u;
            }
        }
        if (msaa_samples != VK_SAMPLE_COUNT_1_BIT) {
            auto it = scene.renderTargets.find(std::string(sr::SpecTex_Default));
            if (it != scene.renderTargets.end()) {
                it->second.sample_count = static_cast<unsigned>(msaa_samples);
            }
        }
        scene.shaderValueUpdater->SetScreenSize(static_cast<sr::i32>(extent.width),
                                                static_cast<sr::i32>(extent.height));
    }

    void finalizeFramePassRequests(sr::Scene& scene) {
        if (frame_prepass == nullptr || frame_finpass == nullptr) return;

        const std::string key(sr::SpecTex_Default);
        auto              it = scene.renderTargets.find(key);
        if (it == scene.renderTargets.end()) {
            if (frame_prepass->setResultRequest(std::nullopt)) {
                invalidatePass(frame_prepass,
                               ToPassInvalidationFlags(PassInvalidation::Resources) |
                                   ToPassInvalidationFlags(PassInvalidation::Attachments));
            }
            if (frame_finpass->setResultRequest(std::nullopt)) {
                invalidatePass(frame_finpass, ToPassInvalidationFlags(PassInvalidation::Resources));
            }
            return;
        }

        auto&                         rt = it->second;
        std::optional<TextureRequest> msaa_request;
        auto                          samples = TextureSampleCount(rt.sample_count);
        if (samples != VK_SAMPLE_COUNT_1_BIT) {
            auto twin_name = MsaaTwinName(key, samples);
            msaa_request   = MakeMsaaTextureRequest(twin_name, rt, samples);
        }

        if (frame_prepass->setResultRequest(MakeRenderTargetNoMipTextureRequest(key, rt),
                                            std::move(msaa_request))) {
            invalidatePass(frame_prepass,
                           ToPassInvalidationFlags(PassInvalidation::Resources) |
                               ToPassInvalidationFlags(PassInvalidation::Attachments));
        }
        if (frame_finpass->setResultRequest(MakeRenderTargetTextureRequest(key, rt))) {
            invalidatePass(frame_finpass, ToPassInvalidationFlags(PassInvalidation::Resources));
        }
    }

    void destroyPasses(const Device& device, RenderingResources& rr) {
        for (auto& record : pass_records) {
            record.resetPrepared(device, rr);
        }
    }

    void finalizeResourceRequests(sr::Scene& scene) {
        // Materialize implicit copy destinations before deriving their usage.
        for (auto& record : pass_records) {
            if (auto* copy = dynamic_cast<CopyPass*>(record.pass))
                record.invalidate(copy->finalizeResourceRequests(scene));
        }
        const bool capture = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR") != nullptr;
        for (auto& [name, rt] : scene.renderTargets) {
            rt.transfer_source      = capture || name == sr::SpecTex_Default || rt.mipmap_level > 1;
            rt.transfer_destination = name == sr::SpecTex_Default || rt.mipmap_level > 1;
        }
        for (const auto& record : pass_records) {
            if (auto* copy = dynamic_cast<CopyPass*>(record.pass)) {
                if (auto it = scene.renderTargets.find(copy->desc().src);
                    it != scene.renderTargets.end())
                    it->second.transfer_source = true;
                if (auto it = scene.renderTargets.find(copy->desc().dst);
                    it != scene.renderTargets.end())
                    it->second.transfer_destination = true;
            }
        }
        finalizeFramePassRequests(scene);
        for (auto& record : pass_records) {
            if (record.pass == nullptr) continue;
            auto flags = record.pass->finalizeResourceRequests(scene);
            if (flags == PassInvalidationNone) continue;
            record.invalidate(flags);
            loaded = false;
        }
    }

    void prepare(sr::Scene& scene, const Device& device, RenderingResources& rr,
                 const sr::RenderSceneSnapshot& render_scene) {
        SnapshotImportedTextureProvider imported_textures(render_scene, scene.imageParser.get());
        struct ProviderScope {
            RenderingResources& resources;
            ProviderScope(RenderingResources& resources, ImportedTextureProvider& provider)
                : resources(resources) {
                resources.imported_texture_provider = &provider;
            }
            ~ProviderScope() { resources.imported_texture_provider = nullptr; }
        } provider_scope(rr, imported_textures);

        for (auto& record : pass_records) {
            record.prepareIfNeeded(scene, device, rr);
        }
        std::vector<std::string> imported_keys { std::string(MissingTextureKey) };
        for (const auto& record : pass_records) {
            if (record.pass == nullptr) continue;
            for (const auto& texture : record.pass->textureRequestDiagnostics()) {
                if (texture.request && texture.request->kind == TextureRequestKind::Imported)
                    imported_keys.push_back(
                        imported_textures.ResolveImportedTextureKey(*texture.request));
            }
        }
        device.tex_cache().RetainImportedTextures(imported_keys);
        device.mesh_cache().evictUnused();
        if (auto* fonts = sr::text::SceneFontCache(scene)) {
            // Include hidden material references, since those can become visible
            // without constructing a new layouter or registering the atlas again.
            for (const auto* material : scene.ResourceIndex().Materials())
                if (material)
                    imported_keys.insert(
                        imported_keys.end(), material->textures.begin(), material->textures.end());
            fonts->TrimUnusedFaces(imported_keys, [&scene](std::string_view key) {
                if (scene.imageParser) scene.imageParser->ReleaseSyntheticImage(key);
                scene.textures.erase(std::string(key));
            });
        }
    }

    void invalidateAllPreparedPasses() {
        for (auto& record : pass_records) record.invalidateAll();
        loaded = false;
    }

    void prepareFrameData(RenderingResources& rr) {
        for (auto& record : pass_records) {
            if (record.pass != nullptr && record.pass->prepared())
                record.pass->prepareFrameData(rr);
        }
        for (auto& record : pass_records) {
            if (record.pass != nullptr && record.pass->prepared())
                record.pass->completeFrameData();
        }
    }

    void rebuildScopes() {
        scopes.clear();
        std::vector<PreparedPassRecord*> pending_scope_passes;

        auto flushScopePasses = [&]() {
            if (pending_scope_passes.empty()) return;
            RenderPassScope scope;
            scope.scoped_passes = std::move(pending_scope_passes);
            scopes.push_back(std::move(scope));
            pending_scope_passes.clear();
        };

        for (auto& record : pass_records) {
            auto* pass = record.pass;
            if (pass->supportsRenderScope()) {
                if (! pending_scope_passes.empty() &&
                    pass->canJoinRenderScopeAfter(*pending_scope_passes.back()->pass)) {
                    pending_scope_passes.push_back(&record);
                } else {
                    flushScopePasses();
                    pending_scope_passes.push_back(&record);
                }
                continue;
            }

            flushScopePasses();
            scopes.push_back(RenderPassScope { .single = &record });
        }

        flushScopePasses();
    }

    struct DiagnosticReadback {
        vvk::VmaBuffer buffer;
        std::string name;
        uint32_t width;
        uint32_t height;
        bool half;
        std::size_t size;
    };
    std::vector<DiagnosticReadback> diagnostic_readbacks;
    std::size_t diagnostic_bytes { 0 };
    uint64_t diagnostic_frame { 0 };
    uint64_t diagnostic_capture_frame { 0 };
    bool diagnostic_finished { false };

    void captureDiagnostic(const Device& device, RenderingResources& rr, VulkanPass* pass, bool input) {
        const char* directory = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR");
        if (directory == nullptr || diagnostic_capture_frame == 0 || diagnostic_frame != diagnostic_capture_frame || diagnostic_readbacks.size() >= 8) return;
        auto* material_pass = dynamic_cast<CustomShaderPass*>(pass);
        if (material_pass == nullptr) return;
        const auto& desc = material_pass->desc();
        if (desc.node == nullptr || desc.node->Mesh() == nullptr) return;
        const auto& mesh = *desc.node->Mesh();
        if (desc.submesh_index >= mesh.Submeshes().size()) return;
        const auto slot = mesh.Submeshes()[desc.submesh_index].material_slot;
        if (slot >= mesh.MaterialSlots().size() || !mesh.MaterialSlots()[slot]) return;
        const auto& shader = mesh.MaterialSlots()[slot]->customShader.shader;
        if (!shader) return;
        const std::string& name = shader->name;
        const bool selected = input ? name.find("godrays_downsample") != std::string::npos
                                    : name.find("color_grading") != std::string::npos ||
                                      name.find("godrays_combine") != std::string::npos ||
                                      name.find("combine_hdr") != std::string::npos;
        if (!selected) return;
        ImageParameters image = desc.vk_output;
        auto request = desc.output_request;
        if (input) {
            if (desc.vk_textures.empty() || desc.vk_textures[0].slots.empty() || desc.texture_bindings.empty()) return;
            image = desc.vk_textures[0].getActive();
            request = desc.texture_bindings[0].request;
        }
        if (!request || !request->cache_key || image.handle == VK_NULL_HANDLE) return;
        const auto format = request->cache_key->format;
        if (format != sr::TextureFormat::RGBA8 && format != sr::TextureFormat::RGBA16F) return;
        const bool half = format == sr::TextureFormat::RGBA16F;
        const std::size_t size = std::size_t(image.extent.width) * image.extent.height * (half ? 8u : 4u);
        if (size == 0 || size > 256u * 1024u * 1024u - diagnostic_bytes) return;
        VkBufferCreateInfo info { .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = size,
                                  .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT };
        VmaAllocationCreateInfo allocation {};
        allocation.usage = VMA_MEMORY_USAGE_CPU_ONLY;
        DiagnosticReadback dump { .name = (input ? "input/" : "output/") + name,
                                  .width = image.extent.width, .height = image.extent.height,
                                  .half = half, .size = size };
        if (vvk::CreateBuffer(device.vma_allocator(), info, allocation, dump.buffer) != VK_SUCCESS) return;
        VkImageMemoryBarrier barrier {
            .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT | VK_ACCESS_SHADER_READ_BIT,
            .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
            .oldLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED, .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
            .image = image.handle,
            .subresourceRange = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 },
        };
        rr.command.PipelineBarrier(VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT |
                                       VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                                   VK_PIPELINE_STAGE_TRANSFER_BIT, 0, barrier);
        VkBufferImageCopy copy { .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 }, .imageExtent = image.extent };
        rr.command.CopyImageToBuffer(image.handle, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, *dump.buffer, copy);
        barrier.srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
        barrier.dstAccessMask = VK_ACCESS_SHADER_READ_BIT;
        barrier.oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        barrier.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        rr.command.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, barrier);
        diagnostic_bytes += size;
        diagnostic_readbacks.push_back(std::move(dump));
    }

    void finishDiagnostics(const Device& device) {
        const char* directory = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR");
        if (directory == nullptr) return;
        if (diagnostic_capture_frame == 0 || diagnostic_finished) return;
        for (std::size_t index = 0; index < diagnostic_readbacks.size(); ++index) {
            auto& dump = diagnostic_readbacks[index];
            void* mapped = nullptr;
            if (dump.buffer.MapMemory(&mapped) != VK_SUCCESS || mapped == nullptr) continue;
            vmaInvalidateAllocation(device.vma_allocator(), dump.buffer.Allocation(), 0, dump.size);
            const auto* data = static_cast<const uint8_t*>(mapped);
            const std::string base = std::string(directory) + "/stage-" + std::to_string(index);
            std::ofstream image(base + ".ppm", std::ios::binary);
            image << "P6\n" << dump.width << " " << dump.height << "\n255\n";
            std::array<uint64_t, 4> nonfinite {}, negative {}, above_one {};
            std::array<double, 4> sums {};
            for (std::size_t pixel = 0; pixel < std::size_t(dump.width) * dump.height; ++pixel) {
                char rgb[3] {};
                for (unsigned channel = 0; channel < 4; ++channel) {
                    double value;
                    if (dump.half) {
                        uint16_t bits;
                        std::memcpy(&bits, data + (pixel * 4 + channel) * 2, 2);
                        const unsigned exp = (bits >> 10) & 31u;
                        const unsigned mantissa = bits & 1023u;
                        value = exp == 31 ? std::numeric_limits<double>::quiet_NaN()
                                : exp == 0 ? std::ldexp(double(mantissa), -24)
                                           : std::ldexp(double(mantissa + 1024), int(exp) - 25);
                        if (bits & 0x8000) value = -value;
                    } else value = double(data[pixel * 4 + channel]) / 255.0;
                    if (!std::isfinite(value)) { ++nonfinite[channel]; value = 0; }
                    else { sums[channel] += value; negative[channel] += value < 0; above_one[channel] += value > 1; }
                    if (channel < 3) rgb[channel] = static_cast<char>(std::clamp(value, 0.0, 1.0) * 255.0 + 0.5);
                }
                image.write(rgb, 3);
            }
            dump.buffer.UnMapMemory();
            std::ofstream metadata(base + ".json");
            metadata << "{\"shader\":" << std::quoted(dump.name) << ",\"width\":" << dump.width
                     << ",\"height\":" << dump.height << ",\"format\":\"" << (dump.half ? "RGBA16F" : "RGBA8")
                     << "\",\"frame\":" << diagnostic_capture_frame << ",\"readback_may_be_corrupted\":true,\"channels\":[";
            for (unsigned c = 0; c < 4; ++c) {
                if (c) metadata << ",";
                metadata << "{\"nonfinite\":" << nonfinite[c] << ",\"negative\":" << negative[c]
                         << ",\"above_one\":" << above_one[c] << ",\"sum\":" << sums[c] << "}";
            }
            metadata << "]}\n";
        }
        diagnostic_readbacks.clear();
        diagnostic_finished = true;
    }

    void execute(const Device& device, RenderingResources& rr) {
        if (const char* directory = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR")) {
            ++diagnostic_frame;
            std::error_code error;
            if (diagnostic_capture_frame == 0 && std::filesystem::exists(std::string(directory) + "/capture", error))
                diagnostic_capture_frame = diagnostic_frame;
        }
        for (auto& scope : scopes) {
            if (scope.single != nullptr) {
                auto* pass = scope.single->pass;
                if (pass->prepared()) {
                    captureDiagnostic(device, rr, pass, true);
                    pass->execute(device, rr);
                    captureDiagnostic(device, rr, pass, false);
                }
                continue;
            }

            auto& scoped_passes = scope.scoped_passes;
            if (scoped_passes.empty()) continue;
            if (scoped_passes.size() == 1) {
                auto* pass = scoped_passes.front()->pass;
                if (pass->prepared()) {
                    captureDiagnostic(device, rr, pass, true);
                    pass->execute(device, rr);
                    captureDiagnostic(device, rr, pass, false);
                }
                continue;
            }

            if (! std::all_of(scoped_passes.begin(), scoped_passes.end(), [](auto* record) {
                    return record->pass->prepared();
                })) {
                continue;
            }

            for (auto* record : scoped_passes) {
                record->pass->prepareRenderScopeDraw(rr);
            }
            captureDiagnostic(device, rr, scoped_passes.front()->pass, true);
            scoped_passes.front()->pass->beginRenderScope(rr);
            for (auto* record : scoped_passes) {
                record->pass->recordRenderScopeDraw(rr);
            }
            scoped_passes.front()->pass->endRenderScope(rr);
            captureDiagnostic(device, rr, scoped_passes.back()->pass, false);
        }
    }
};

void ReleaseCompletedRetiredResources(RenderingResources& rr) {
    if (rr.pipeline_retire_queue.pending() == 0) return;
    rr.pipeline_retire_queue.ReleaseAllReady();
    rr.pipeline_cache.PruneExpired();
    rr.render_pass_cache.PruneExpired();
    rr.framebuffer_cache.PruneExpired();
}

struct VulkanRender::Impl {
    Impl()  = default;
    ~Impl() = default;

    bool init(RenderInitInfo);
    void destroy();

    bool submit(gpu::Frame&, bool present);
    void flushPendingFrame();

    bool CreateRenderingResource(RenderingResources&);
    void DestroyRenderingResource(RenderingResources&);

    void clearLastRenderGraph(RenderGraphResourceRetention);
    void compileRenderGraph(Scene&, rg::RenderGraph&);
    void compileRenderGraph(Scene&, rg::RenderGraph&, const RenderSceneSnapshot&);
    void refreshPreparedResources(Scene&);
    void refreshPreparedResources(Scene&, const RenderSceneSnapshot&);
    void invalidatePreparedRenderItems(std::span<const sr::RenderItemId>, PassInvalidationFlags);
    void refreshPreparedRenderItems(Scene&, const RenderSceneSnapshot&,
                                    std::span<const sr::RenderItemId>, PassInvalidationFlags);
    void refreshPreparedMaterial(Scene&, const RenderSceneSnapshot&, sr::SceneMaterialId,
                                 PassInvalidationFlags);
    bool refreshPreparedMaterialTextures(Scene&, const RenderSceneSnapshot&, sr::SceneMaterialId);
    bool refreshPreparedMaterialTextures(Scene&, const RenderSceneSnapshot&,
                                         std::span<const sr::SceneMaterialId>);
    void refreshPreparedMesh(Scene&, const RenderSceneSnapshot&, sr::SceneMeshId,
                             PassInvalidationFlags);
    std::vector<PreparedPassDiagnostic> preparedPassDiagnostics() const;
    void                                UpdateCameraFillMode(Scene&, sr::FillMode);
    std::array<bool, 2> UpdateCameraPosition(Scene&, sr::FillMode, WallpaperPosition);

    bool                       initRes();
    bool                       acquireUploadCommandSlot(RenderingResources&, std::size_t&);
    bool                       commitPreparedUploads();
    bool                       drawFrameOffscreen();
    bool                       resize(unsigned width, unsigned height);
    bool                       retireInFlightFrame();
    bool                       waitForPendingUploads();
    bool                       prepareForResourceMutation();
    void                       finishMeshUpload();
    void                       fail(VkResult);
    void                       evictUnusedMeshes();

    Instance                m_instance;
    std::unique_ptr<Device> m_device;

    std::unique_ptr<PrePass> m_prepass { nullptr };
    std::unique_ptr<FinPass> m_finpass { nullptr };

    gpu::Device output;
    gpu::Image result;
    void* result_texture {};
    RenderInitInfo config;
    FramePixels pending_readback;
    std::vector<RenderOutput> outputs;
    std::vector<gpu::Output> destinations;
    bool waiting {};
    bool tracked {};
    bool diagnostics {};

    std::unique_ptr<StagingBuffer> m_dyn_buf { nullptr };
    ShaderReflectionCache          m_shader_reflection_cache;

    vvk::CommandBuffers             m_cmds;
    std::vector<vvk::CommandBuffer> m_upload_cmds;
    std::vector<uint64_t>           m_upload_cmd_values;
    std::size_t                     m_next_upload_cmd { 0 };
    vvk::CommandBuffer              m_render_cmd;

    std::atomic<bool> m_inited { false };

    // MSAA sample count for the screen RT only. 1bit = disabled.
    // Resolved against device's framebufferColorSampleCounts in init().
    VkSampleCountFlagBits m_msaa_samples { VK_SAMPLE_COUNT_1_BIT };

    RenderingResources           m_rendering_resources;
    bool                         m_frame_in_flight { false };
    bool                         m_mesh_upload_pending { false };
    std::atomic<bool>            m_failed { false };
    bool                         m_skip_wait_idle { false };
    VkResult                     m_failure_result { VK_SUCCESS };

    RenderProgram m_program;
};

VulkanRender::VulkanRender(): pImpl(std::make_unique<Impl>()) {}
VulkanRender::~VulkanRender() {};

bool VulkanRender::inited() const { return pImpl->m_inited; }
bool VulkanRender::failed() const { return pImpl->m_failed || pImpl->output.failed(); }
bool VulkanRender::readyToDraw() const {
    return pImpl->m_inited && !failed() && pImpl->m_program.loaded && pImpl->m_finpass->prepared();
}

void VulkanRender::pumpVideoTextures(double dt_seconds) {
    if (! pImpl->m_inited || ! pImpl->m_device) return;
    if (!pImpl->m_device->tex_cache().PumpVideoTextures(dt_seconds)) pImpl->fail(VK_ERROR_UNKNOWN);
}

void VulkanRender::pumpFontAtlases(Scene& scene) {
    if (! pImpl->m_inited || ! pImpl->m_device) return;
    auto* fc = sr::text::SceneFontCache(scene);
    if (fc == nullptr) return;
    auto& tex = pImpl->m_device->tex_cache();
    for (auto* face : fc->Faces()) {
        if (face == nullptr) continue;
        auto rects = face->DirtyRects();
        if (rects.empty()) continue;
        // Coalesce all dirty rects into one AABB. Typical: ≤ a handful of
        // glyph slots per frame, so a single upload covering the union beats
        // submitting one copy per rect.
        std::uint32_t min_x = rects[0].x;
        std::uint32_t min_y = rects[0].y;
        std::uint32_t max_x = rects[0].x + rects[0].w;
        std::uint32_t max_y = rects[0].y + rects[0].h;
        for (auto& r : rects.subspan(1)) {
            if (r.x < min_x) min_x = r.x;
            if (r.y < min_y) min_y = r.y;
            const std::uint32_t rx2 = r.x + r.w;
            const std::uint32_t ry2 = r.y + r.h;
            if (rx2 > max_x) max_x = rx2;
            if (ry2 > max_y) max_y = ry2;
        }
        const auto fm     = face->Metrics();
        const auto pixels = face->AtlasPixels();
        const bool uploaded = tex.UploadFontAtlasRegion(face->AtlasUrl(),
                                                        pixels.data(),
                                                        fm.atlas_w,
                                                        min_x,
                                                        min_y,
                                                        max_x - min_x,
                                                        max_y - min_y);
        // Clear when the copy is queued, and also when no VkImage exists yet:
        // the pixels are then already in the CPU buffer CreateTex aliases on
        // its first call. Stay pending only if an image was there and the
        // upload itself failed.
        if (uploaded || ! tex.HasFontAtlasImage(face->AtlasUrl())) face->ClearDirtyRects();
    }
}

bool VulkanRender::init(RenderInitInfo info) { return pImpl->init(std::move(info)); }
void VulkanRender::destroy() { pImpl->destroy(); }
bool VulkanRender::drawFrame(Scene& scene, double dt, std::shared_ptr<void> target,
                             std::function<void(bool)> completed) {
    if (!readyToDraw() || !pImpl->retireInFlightFrame()) return false;
    pumpVideoTextures(dt);
    pumpFontAtlases(scene);
    auto& p = *pImpl;
    if (!p.drawFrameOffscreen()) return false;
    gpu::Frame frame;
    frame.pixel_buffer = std::move(target);
    frame.completed = std::move(completed);
    frame.readback = std::exchange(p.pending_readback, {});
    return p.submit(frame, true);
}
bool VulkanRender::waitingForDrawable() const { return pImpl->waiting && !failed(); }
bool VulkanRender::replayFrame(FramePixels readback) {
    if (!readyToDraw()) return false;
    gpu::Frame frame;
    const bool present = !readback;
    frame.readback = std::move(readback);
    return pImpl->submit(frame, present);
}
void VulkanRender::requestReadback(FramePixels callback) {
    pImpl->pending_readback = std::move(callback);
}
bool VulkanRender::acceptsShader(Scene&, const SceneMaterial&, const SceneShader& shader) {
    return pImpl->m_shader_reflection_cache.Query(shader) != nullptr;
}
void VulkanRender::flushPendingFrame() { pImpl->flushPendingFrame(); }
void VulkanRender::clearLastRenderGraph(RenderGraphResourceRetention retention) {
    pImpl->clearLastRenderGraph(retention);
};
void VulkanRender::compileRenderGraph(Scene& scene, rg::RenderGraph& rg) {
    pImpl->compileRenderGraph(scene, rg);
}
void VulkanRender::compileRenderGraph(Scene& scene, rg::RenderGraph& rg,
                                      const RenderSceneSnapshot& render_scene) {
    pImpl->compileRenderGraph(scene, rg, render_scene);
}
void VulkanRender::refreshPreparedResources(Scene& scene) {
    pImpl->refreshPreparedResources(scene);
}
void VulkanRender::refreshPreparedResources(Scene& scene, const RenderSceneSnapshot& render_scene) {
    pImpl->refreshPreparedResources(scene, render_scene);
}
void VulkanRender::invalidatePreparedRenderItems(std::span<const sr::RenderItemId> render_items,
                                                 PassInvalidationFlags              flags) {
    pImpl->invalidatePreparedRenderItems(render_items, flags);
}
void VulkanRender::refreshPreparedRenderItems(Scene& scene, const RenderSceneSnapshot& render_scene,
                                              std::span<const sr::RenderItemId> render_items,
                                              PassInvalidationFlags              flags) {
    pImpl->refreshPreparedRenderItems(scene, render_scene, render_items, flags);
}
bool VulkanRender::refreshPreparedMaterial(Scene& scene, const RenderSceneSnapshot& render_scene,
                                           sr::SceneMaterialId  material,
                                           PassInvalidationFlags flags) {
    pImpl->refreshPreparedMaterial(scene, render_scene, material, flags);
    return readyToDraw();
}
bool VulkanRender::refreshPreparedMaterialTextures(Scene&                     scene,
                                                   const RenderSceneSnapshot& render_scene,
                                                   sr::SceneMaterialId       material) {
    return pImpl->refreshPreparedMaterialTextures(scene, render_scene, material);
}
bool VulkanRender::refreshPreparedMaterialTextures(
    Scene& scene, const RenderSceneSnapshot& render_scene,
    std::span<const sr::SceneMaterialId> materials) {
    return pImpl->refreshPreparedMaterialTextures(scene, render_scene, materials);
}
void VulkanRender::refreshPreparedMesh(Scene& scene, const RenderSceneSnapshot& render_scene,
                                       sr::SceneMeshId mesh, PassInvalidationFlags flags) {
    pImpl->refreshPreparedMesh(scene, render_scene, mesh, flags);
}
std::vector<PreparedPassDiagnostic> VulkanRender::preparedPassDiagnostics() const {
    return pImpl->preparedPassDiagnostics();
}
void VulkanRender::evictUnusedMeshes() {
    pImpl->evictUnusedMeshes();
};
void VulkanRender::UpdateCameraFillMode(Scene& scene, sr::FillMode fill) {
    pImpl->UpdateCameraFillMode(scene, fill);
};

std::array<bool, 2> VulkanRender::UpdateCameraPosition(Scene& scene, sr::FillMode fill,
                                                     WallpaperPosition position) {
    return pImpl->UpdateCameraPosition(scene, fill, position);
}

bool VulkanRender::resize(uint32_t width, uint32_t height) {
    return width && height && width <= 16384 && height <= 16384 && pImpl->resize(width, height);
}

bool VulkanRender::Impl::init(RenderInitInfo info) {
    if (m_inited) return true;

    if (!info.width || !info.height || info.width > 16384 || info.height > 16384) return false;
    VkExtent2D extent { info.width, info.height };
    rstd_info("Vulkan scene target {}x{}", extent.width, extent.height);

    std::vector<Extension> inst_exts { base_inst_exts.begin(), base_inst_exts.end() };
    std::vector<Extension> device_exts { base_device_exts.begin(), base_device_exts.end() };
    if (!Instance::Create(m_instance, inst_exts, {}, SCENERENDERER_VULKAN_VERSION)) {
        rstd_error("init vulkan failed");
        return false;
    }
    {
        auto surface   = *m_instance.surface();
        auto check_gpu = [&device_exts, surface](const vvk::PhysicalDevice& gpu) {
            return Device::CheckGPU(gpu, device_exts, surface);
        };
        if (! m_instance.ChoosePhysicalDevice(check_gpu, gpu::Device::defaultRegistryID())) return false;
    }

    {
        m_device = std::make_unique<Device>();
        if (! Device::Create(m_instance, device_exts, extent, *m_device, info.cache_dir, info.scene_key)) {
            rstd_error("init vulkan device failed");
            return false;
        }
    }

    {
        // Map requested integer to a bit; clamp down to highest supported bit
        // not exceeding the request, given device's framebufferColorSampleCounts.
        const uint32_t           requested = info.msaa_samples == 0 ? 1u : info.msaa_samples;
        const VkSampleCountFlags supported = m_device->limits().framebufferColorSampleCounts;
        VkSampleCountFlagBits    chosen    = VK_SAMPLE_COUNT_1_BIT;
        constexpr std::array<VkSampleCountFlagBits, 6> ladder { {
            VK_SAMPLE_COUNT_64_BIT,
            VK_SAMPLE_COUNT_32_BIT,
            VK_SAMPLE_COUNT_16_BIT,
            VK_SAMPLE_COUNT_8_BIT,
            VK_SAMPLE_COUNT_4_BIT,
            VK_SAMPLE_COUNT_2_BIT,
        } };
        for (auto bit : ladder) {
            if ((uint32_t)bit <= requested && (supported & bit)) {
                chosen = bit;
                break;
            }
        }
        m_msaa_samples = chosen;
        rstd_info("msaa requested={} actual={}", requested, (uint32_t)m_msaa_samples);
    }

    config = std::move(info);
    diagnostics = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR") != nullptr;
    void* queue = ExportCommandQueue(*m_device);
    if (!queue || !output.start({}, config.failure_callback, queue) || !initRes()) return false;
    m_device->tex_cache().SetVideoOutput(output, config.video_hwdec != "none", config.manual_frames);
    m_inited = true;
    return m_inited;
}

bool VulkanRender::Impl::initRes() {
    m_prepass = std::make_unique<PrePass>(PrePass::Desc {});
    m_finpass = std::make_unique<FinPass>(FinPass::Desc {});
    m_dyn_buf = std::make_unique<StagingBuffer>(*m_device,
                                                2 * 1024 * 1024,
                                                VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
                                                    VK_BUFFER_USAGE_INDEX_BUFFER_BIT |
                                                    VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT);
    if (! m_dyn_buf->allocate()) return false;
    {
        auto& pool = m_device->cmd_pool();
        VVK_CHECK_BOOL_RE(pool.Allocate(vk_command_num, VK_COMMAND_BUFFER_LEVEL_PRIMARY, m_cmds));
        m_upload_cmds.clear();
        m_upload_cmds.reserve(vk_upload_command_num);
        for (uint32_t i = 0; i < vk_upload_command_num; ++i) {
            m_upload_cmds.emplace_back(m_cmds[i], m_device->handle().Dispatch());
        }
        m_upload_cmd_values.assign(vk_upload_command_num, 0);
        m_next_upload_cmd = 0;
        m_render_cmd =
            vvk::CommandBuffer(m_cmds[vk_upload_command_num], m_device->handle().Dispatch());
    }
    if (! CreateRenderingResource(m_rendering_resources)) return false;

    return true;
}

void VulkanRender::Impl::destroy() {
    if (! m_inited) return;
    if (m_device && m_device->handle()) {
        output.wait();
        result.reset();
        if (! m_skip_wait_idle) VVK_CHECK(m_device->handle().WaitIdle());

        m_program.destroyPasses(*m_device, m_rendering_resources);
        ReleaseCompletedRetiredResources(m_rendering_resources);
        m_program.clear();
        m_dyn_buf->destroy();
        m_device->mesh_cache().destroy();

        m_device->Destroy(! m_skip_wait_idle);
    }
    m_instance.Destroy();
}

bool VulkanRender::Impl::CreateRenderingResource(RenderingResources& rr) {
    rr.command = m_render_cmd;
    VVK_CHECK_BOOL_RE(m_device->handle().CreateFence(
        VkFenceCreateInfo {
            .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,
            .pNext = nullptr,
            .flags = VK_FENCE_CREATE_SIGNALED_BIT,
        },
        rr.fence_frame));

    rr.fence_frame.Reset();

    {
        VkSemaphoreTypeCreateInfo type_info {
            .sType         = VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
            .pNext         = nullptr,
            .semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE,
            .initialValue  = 0,
        };
        VkSemaphoreCreateInfo ci {
            .sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,
            .pNext = &type_info,
            .flags = 0,
        };
        VVK_CHECK_BOOL_RE(m_device->handle().CreateSemaphore(ci, rr.sem_upload));
    }

    rr.dyn_buf                 = m_dyn_buf.get();
    rr.shader_reflection_cache = &m_shader_reflection_cache;
    return true;
}

void VulkanRender::Impl::DestroyRenderingResource(RenderingResources& rr) {}

bool VulkanRender::Impl::acquireUploadCommandSlot(RenderingResources& rr, std::size_t& slot) {
    if (m_upload_cmds.empty() || m_failed) return false;
    slot                       = m_next_upload_cmd;
    m_next_upload_cmd      = (m_next_upload_cmd + 1) % m_upload_cmds.size();

    const uint64_t wait_value = m_upload_cmd_values[slot];
    if (wait_value != 0) {
        uint64_t counter = 0;
        VkResult res = rr.sem_upload.GetCounter(&counter);
        if (res != VK_SUCCESS) {
            fail(res);
            return false;
        }
        if (counter < wait_value) {
            res = rr.sem_upload.Wait(wait_value, vk_wait_time);
            if (res == VK_TIMEOUT) return false;
            if (res != VK_SUCCESS) {
                fail(res);
                return false;
            }
        }
        m_upload_cmd_values[slot] = 0;
    }
    return true;
}

bool VulkanRender::Impl::commitPreparedUploads() {
    if (m_failed) return false;
    auto& rr    = m_rendering_resources;
    auto& cache = m_device->mesh_cache();
    if (! cache.beginPendingUploads()) {
        fail(VK_ERROR_INITIALIZATION_FAILED);
        return false;
    }
    auto& textures = m_device->tex_cache();
    if (!cache.hasPendingUploadChunk() && !textures.HasVideoInitializations()) {
        cache.finishPendingUploads();
        cache.completePendingUploads();
        m_program.loaded = true;
        return true;
    }

    uint64_t final_value = 0;
    while (cache.hasPendingUploadChunk() || textures.HasVideoInitializations()) {
        std::size_t slot = 0;
        if (! acquireUploadCommandSlot(rr, slot)) {
            cache.cancelPendingUploads();
            return false;
        }
        auto& cmd = m_upload_cmds[slot];
        VkResult res = cmd.Begin(VkCommandBufferBeginInfo {
            .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
            .pNext = nullptr,
            .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
        });
        if (res != VK_SUCCESS) {
            cache.cancelPendingUploads();
            fail(res);
            return false;
        }
        if (textures.HasVideoInitializations()) textures.RecordVideoInitializations(cmd);
        if (cache.hasPendingUploadChunk() && !cache.recordPendingUploadChunk(cmd, vk_mesh_upload_chunk_size)) {
            cache.cancelPendingUploads();
            fail(VK_ERROR_INITIALIZATION_FAILED);
            return false;
        }
        res = cmd.End();
        if (res != VK_SUCCESS) {
            cache.cancelPendingUploads();
            fail(res);
            return false;
        }

        const uint64_t signal_value = ++rr.upload_timeline_value;
        VkTimelineSemaphoreSubmitInfo timeline_info {
            .sType                     = VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO,
            .pNext                     = nullptr,
            .waitSemaphoreValueCount   = 0,
            .pWaitSemaphoreValues      = nullptr,
            .signalSemaphoreValueCount = 1,
            .pSignalSemaphoreValues    = &signal_value,
        };
        VkSubmitInfo sub_info {
            .sType                = VK_STRUCTURE_TYPE_SUBMIT_INFO,
            .pNext                = &timeline_info,
            .commandBufferCount   = 1,
            .pCommandBuffers      = cmd.address(),
            .signalSemaphoreCount = 1,
            .pSignalSemaphores    = rr.sem_upload.address(),
        };
        res = m_device->graphics_queue().handle.Submit(sub_info, {});
        if (res != VK_SUCCESS) {
            cache.cancelPendingUploads();
            fail(res);
            return false;
        }
        m_upload_cmd_values[slot] = signal_value;
        final_value               = signal_value;
    }

    cache.finishPendingUploads();
    m_mesh_upload_pending       = true;
    rr.pending_upload_value     = final_value;
    m_program.loaded            = true;
    return true;
}

void VulkanRender::Impl::fail(VkResult result) {
    if (result == VK_SUCCESS || m_failed.exchange(true)) return;
    m_failure_result = result;
    m_skip_wait_idle = result == VK_TIMEOUT || result == VK_ERROR_DEVICE_LOST;
    m_program.loaded = false;
    rstd_error("renderer failed: {}", vvk::ToString(result));
    if (config.failure_callback) config.failure_callback(std::string(vvk::ToString(result)));
}

void VulkanRender::Impl::finishMeshUpload() {
    if (! m_mesh_upload_pending) return;
    m_device->mesh_cache().completePendingUploads();
    m_mesh_upload_pending = false;
    std::fill(m_upload_cmd_values.begin(), m_upload_cmd_values.end(), 0);
}

bool VulkanRender::Impl::waitForPendingUploads() {
    if (m_failed) return false;
    auto& rr = m_rendering_resources;
    if (rr.pending_upload_value == 0) return true;
    const VkResult res = rr.sem_upload.Wait(rr.pending_upload_value, vk_wait_time);
    if (res == VK_TIMEOUT) return false;
    if (res != VK_SUCCESS) {
        fail(res);
        return false;
    }
    finishMeshUpload();
    rr.pending_upload_value = 0;
    return true;
}

bool VulkanRender::Impl::prepareForResourceMutation() {
    if (!retireInFlightFrame()) return false;
    if (result) output.wait();
    return waitForPendingUploads();
}

void VulkanRender::Impl::evictUnusedMeshes() {
    if (! m_device || ! prepareForResourceMutation()) return;
    m_device->mesh_cache().evictUnused();
}

bool VulkanRender::Impl::submit(gpu::Frame& frame, bool present) {
    if (!result || result_texture != m_finpass->texture()) {
        result_texture = m_finpass->texture();
        result = output.importTexture(result_texture, tracked);
        if (!result) {
            fail(VK_ERROR_INITIALIZATION_FAILED);
            return false;
        }
    }
    if ((!tracked || diagnostics) && !retireInFlightFrame()) return false;
    frame.result = result;
    if (!frame.readback && config.readback) frame.readback = config.readback();
    if (present) {
        outputs.clear();
        destinations.clear();
        if (config.outputs) config.outputs(outputs);
        for (auto& item : outputs)
            destinations.push_back({ std::move(item.layer), item.metalfx,
                                     std::move(item.prepared), std::move(item.presented) });
        frame.outputs = destinations;
        waiting = false;
        frame.waiting_for_drawable = &waiting;
    }
    if (!output.submit(frame)) return false;
    if (!tracked) output.wait();
    return true;
}

bool VulkanRender::Impl::retireInFlightFrame() {
    if (m_failed) return false;
    if (! m_frame_in_flight) return true;
    RenderingResources& rr = m_rendering_resources;
    VkResult res = rr.fence_frame.Wait(vk_wait_time);
    if (res != VK_SUCCESS) {
        fail(res);
        return false;
    }
    m_frame_in_flight = false;
    ReleaseCompletedRetiredResources(rr);
    if (diagnostics) m_program.finishDiagnostics(*m_device);
    m_device->tex_cache().ReleaseRecordedUploads();
    finishMeshUpload();
    rr.pending_upload_value = 0;
    res = rr.fence_frame.Reset();
    if (res != VK_SUCCESS) {
        fail(res);
        return false;
    }
    return true;
}

void VulkanRender::Impl::flushPendingFrame() {
    if (retireInFlightFrame()) (void)waitForPendingUploads();
    output.wait();
}

bool VulkanRender::Impl::drawFrameOffscreen() {
    if (m_failed || !m_finpass->prepared()) return false;
    RenderingResources& rr = m_rendering_resources;
    m_program.prepareFrameData(rr);

    VkResult command_res = rr.command.Begin(VkCommandBufferBeginInfo {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .pNext = nullptr,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    });
    if (command_res != VK_SUCCESS) {
        fail(command_res);
        return false;
    }
    m_device->tex_cache().RecordPendingUploads(rr.command);
    if (! m_dyn_buf->recordUpload(rr.command)) {
        fail(VK_ERROR_INITIALIZATION_FAILED);
        return false;
    }

    m_program.execute(*m_device, rr);

    command_res = rr.command.End();
    if (command_res != VK_SUCCESS) {
        fail(command_res);
        return false;
    }

    const bool                 wait_upload = rr.pending_upload_value != 0;
    std::array<VkSemaphore, 1> wait_semaphores {
        *rr.sem_upload,
    };
    std::array<VkPipelineStageFlags, 1> wait_stages {
        vk_upload_wait_stages,
    };
    std::array<uint64_t, 1> wait_values {
        rr.pending_upload_value,
    };
    VkTimelineSemaphoreSubmitInfo timeline_info {
        .sType                     = VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO,
        .pNext                     = nullptr,
        .waitSemaphoreValueCount   = wait_upload ? 1u : 0u,
        .pWaitSemaphoreValues      = wait_upload ? wait_values.data() : nullptr,
        .signalSemaphoreValueCount = 0,
        .pSignalSemaphoreValues    = nullptr,
    };
    VkSubmitInfo sub_info {
        .sType                = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .pNext                = wait_upload ? &timeline_info : nullptr,
        .waitSemaphoreCount   = wait_upload ? 1u : 0u,
        .pWaitSemaphores      = wait_upload ? wait_semaphores.data() : nullptr,
        .pWaitDstStageMask    = wait_upload ? wait_stages.data() : nullptr,
        .commandBufferCount   = 1,
        .pCommandBuffers      = rr.command.address(),
        .signalSemaphoreCount = 0,
        .pSignalSemaphores    = nullptr,
    };
    VkResult res = m_device->graphics_queue().handle.Submit(sub_info, *rr.fence_frame);
    if (res != VK_SUCCESS) {
        fail(res);
        return false;
    }

    m_frame_in_flight = true;
    return true;
}

bool VulkanRender::Impl::resize(unsigned width, unsigned height) {
    if (! m_inited || ! m_device || m_failed) return false;
    auto& cur            = m_device->out_extent();
    bool  extent_changed = (width != cur.width) || (height != cur.height);
    if (!extent_changed) return false;
    flushPendingFrame();
    if (m_failed) return false;
    // Drain GPU work for the previous extent's resources before tearing
    // down the texture cache + render passes inside compileRenderGraph
    // (which the caller will run next).
    const VkResult res = m_device->handle().WaitIdle();
    if (res != VK_SUCCESS) {
        fail(res);
        return false;
    }
    finishMeshUpload();
    m_rendering_resources.pending_upload_value = 0;
    std::fill(m_upload_cmd_values.begin(), m_upload_cmd_values.end(), 0);
    m_device->set_out_extent(VkExtent2D { width, height });
    return true;
}

std::array<bool, 2> VulkanRender::Impl::UpdateCameraPosition(
    sr::Scene& scene, sr::FillMode fillmode, WallpaperPosition position) {
    const auto extent = m_device->out_extent();
    return UpdateCameraPositionForExtent(scene, fillmode, position, extent.width, extent.height);
}

void VulkanRender::Impl::UpdateCameraFillMode(sr::Scene& scene, sr::FillMode fillmode) {
    const auto extent = m_device->out_extent();
    UpdateCameraFillModeForExtent(scene, fillmode, extent.width, extent.height);
}

void VulkanRender::Impl::clearLastRenderGraph(RenderGraphResourceRetention retention) {
    flushPendingFrame();
    if (m_failed) return;
    result.reset();
    m_program.destroyPasses(*m_device, m_rendering_resources);
    ReleaseCompletedRetiredResources(m_rendering_resources);
    m_program.clear();
    if (retention == RenderGraphResourceRetention::ReleaseSceneTextures) {
        m_device->tex_cache().Clear();
        m_shader_reflection_cache.Clear();
    } else {
        m_device->tex_cache().ClearTransientGraphResources();
    }
    m_device->mesh_cache().onRenderGraphCleared();

    m_dyn_buf->destroy();
    m_dyn_buf->allocate();
}

void VulkanRender::Impl::compileRenderGraph(Scene& scene, rg::RenderGraph& rg) {
    auto render_scene = ExtractRenderSceneSnapshot(scene);
    compileRenderGraph(scene, rg, render_scene);
}

void VulkanRender::Impl::compileRenderGraph(Scene& scene, rg::RenderGraph& rg,
                                            const RenderSceneSnapshot& render_scene) {
    if (! m_inited || m_failed || ! prepareForResourceMutation()) return;
    m_program.loaded = false;

    m_program.buildFromGraph(rg);
    m_program.injectFramePasses(*m_prepass, *m_finpass);

    const auto limits = m_device->gpu().GetProperties().limits;
    const VkExtent2D max_framebuffer_extent {
        std::min(limits.maxImageDimension2D, limits.maxFramebufferWidth),
        std::min(limits.maxImageDimension2D, limits.maxFramebufferHeight),
    };
    m_program.finalizeRenderTargetSizes(
        scene, m_device->out_extent(), max_framebuffer_extent, m_msaa_samples);
    m_program.finalizeResourceRequests(scene);
    auto& textures = m_device->tex_cache();
    textures.BeginVideoTextureActivity();
    textures.SetTransientTextureAliasing(true);
    m_program.prepare(scene, *m_device, m_rendering_resources, render_scene);
    textures.SetTransientTextureAliasing(false);
    m_program.rebuildScopes();

    (void)commitPreparedUploads();
};

void VulkanRender::Impl::refreshPreparedResources(Scene& scene) {
    auto render_scene = ExtractRenderSceneSnapshot(scene);
    refreshPreparedResources(scene, render_scene);
}

void VulkanRender::Impl::refreshPreparedResources(Scene&                     scene,
                                                  const RenderSceneSnapshot& render_scene) {
    if (! m_inited || m_failed || m_program.pass_records.empty() ||
        ! prepareForResourceMutation())
        return;

    const auto limits = m_device->gpu().GetProperties().limits;
    const VkExtent2D max_framebuffer_extent {
        std::min(limits.maxImageDimension2D, limits.maxFramebufferWidth),
        std::min(limits.maxImageDimension2D, limits.maxFramebufferHeight),
    };
    m_program.finalizeRenderTargetSizes(
        scene, m_device->out_extent(), max_framebuffer_extent, m_msaa_samples);
    m_program.finalizeResourceRequests(scene);
    m_program.prepare(scene, *m_device, m_rendering_resources, render_scene);
    m_program.rebuildScopes();

    (void)commitPreparedUploads();
}

void VulkanRender::Impl::invalidatePreparedRenderItems(
    std::span<const sr::RenderItemId> render_items, PassInvalidationFlags flags) {
    if (! m_inited || m_failed) return;
    m_program.invalidateRenderItems(render_items, flags);
}

void VulkanRender::Impl::refreshPreparedRenderItems(Scene&                             scene,
                                                    const RenderSceneSnapshot&         render_scene,
                                                    std::span<const sr::RenderItemId> render_items,
                                                    PassInvalidationFlags              flags) {
    invalidatePreparedRenderItems(render_items, flags);
    refreshPreparedResources(scene, render_scene);
}

void VulkanRender::Impl::refreshPreparedMaterial(Scene&                     scene,
                                                 const RenderSceneSnapshot& render_scene,
                                                 sr::SceneMaterialId       material,
                                                 PassInvalidationFlags      flags) {
    refreshPreparedRenderItems(scene, render_scene, render_scene.renderItemsFor(material), flags);
}

bool VulkanRender::Impl::refreshPreparedMaterialTextures(Scene&                     scene,
                                                         const RenderSceneSnapshot& render_scene,
                                                         sr::SceneMaterialId       material) {
    std::array materials { material };
    return refreshPreparedMaterialTextures(scene, render_scene, std::span(materials));
}

bool VulkanRender::Impl::refreshPreparedMaterialTextures(
    Scene& scene, const RenderSceneSnapshot& render_scene,
    std::span<const sr::SceneMaterialId> materials) {
    if (! m_inited || m_program.pass_records.empty()) return true;
    std::vector<SceneDrawItemId> draw_items;
    for (auto material : materials) {
        for (auto item : render_scene.renderItemsFor(material)) {
            if (auto* record = render_scene.renderItem(item))
                draw_items.push_back(record->scene_draw_item);
        }
    }
    bool requires_graph_rebuild =
        m_program.refreshMaterialTextureBindings(render_scene, draw_items);
    if (requires_graph_rebuild) return false;
    refreshPreparedResources(scene, render_scene);
    return true;
}

void VulkanRender::Impl::refreshPreparedMesh(Scene& scene, const RenderSceneSnapshot& render_scene,
                                             sr::SceneMeshId mesh, PassInvalidationFlags flags) {
    refreshPreparedRenderItems(scene, render_scene, render_scene.renderItemsFor(mesh), flags);
}

std::vector<PreparedPassDiagnostic> VulkanRender::Impl::preparedPassDiagnostics() const {
    return m_program.diagnostics();
}
