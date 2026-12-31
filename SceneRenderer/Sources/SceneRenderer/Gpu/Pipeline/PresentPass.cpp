module;

#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.h>
#include <rstd/macro.hpp>
#include "vk_mem_alloc.h"
#include "vvk/macros.hpp"

module sr.render;
import rstd.log;
import rstd.cppstd;
import sr.vulkan;
import sr.scene;

using namespace sr::vulkan;

void* sr::vulkan::ExportCommandQueue(const Device& device) {
    auto export_metal_objects = device.handle().Dispatch().vkExportMetalObjectsEXT;
    if (export_metal_objects == nullptr) return nullptr;

    VkExportMetalCommandQueueInfoEXT queue_info {
        .sType           = VK_STRUCTURE_TYPE_EXPORT_METAL_COMMAND_QUEUE_INFO_EXT,
        .pNext           = nullptr,
        .queue           = *device.graphics_queue().handle,
        .mtlCommandQueue = nullptr,
    };
    VkExportMetalObjectsInfoEXT export_info {
        .sType = VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECTS_INFO_EXT,
        .pNext = &queue_info,
    };
    export_metal_objects(*device.handle(), &export_info);
    return reinterpret_cast<void*>(queue_info.mtlCommandQueue);
}

FinPass::FinPass(const Desc& desc): m_desc(desc) {}

bool FinPass::setResultRequest(std::optional<TextureRequest> request) {
    return SetTextureRequestIfChanged(m_desc.result_request, std::move(request));
}

std::vector<PassTextureRequestDiagnostic> FinPass::textureRequestDiagnostics() const {
    return {
        PassTextureRequestDiagnostic {
            .role    = "frame-result",
            .name    = std::string(m_desc.result),
            .request = m_desc.result_request,
        },
    };
}

void FinPass::prepare(Scene& scene, const Device& device, RenderingResources& /*rr*/) {
    RenderResourceSystem resources(device);

    auto tex_name = std::string(m_desc.result);
    if (scene.renderTargets.count(tex_name) == 0) {
        rstd_error("FinPass: scene render target \"{}\" not found", tex_name);
        return;
    }
    auto& rt      = scene.renderTargets.at(tex_name);
    auto  request = m_desc.result_request.value_or(MakeRenderTargetTextureRequest(tex_name, rt));
    auto  opt     = resources.EnsureTexture(request);
    if (! opt.has_value()) {
        rstd_error("FinPass: TextureCache::Query(\"{}\") failed", tex_name);
        return;
    }
    m_texture = ExportMetalTexture(device, *opt);
    setPrepared(m_texture != nullptr);
}

void FinPass::destory(const Device&, RenderingResources&) {
    setPrepared(false);
    clearReleaseTexs();
    m_texture = nullptr;
}
