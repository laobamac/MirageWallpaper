//
//  BlitPass.cpp
//  Mirage Wallpaper
//
//  Created on 2026/12/31.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

#include <rstd/macro.hpp>
#include "Utils/AutoDeletor.hpp"
#include "vvk/macros.hpp"

module sr.render;
import sr.spec_texs;
import sr.core;
import rstd.log;
import rstd.cppstd;
import sr.vulkan;
import sr.scene;

using namespace sr::vulkan;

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
    scene.renderTargets[m_desc.dst] = std::move(rt);
}

void CopyPass::prepare(Scene& scene, const Device& device, RenderingResources& rr) {
    RenderResourceSystem resources(device);

    if (scene.renderTargets.count(m_desc.src) == 0) {
        rstd_error("{} not found", m_desc.src);
        return;
    }
    ensureDestinationRenderTarget(scene);

    std::array<std::string, 2>                    textures    = { m_desc.src, m_desc.dst };
    std::array<ImageParameters*, 2>               vk_textures = { &m_desc.vk_src, &m_desc.vk_dst };
    std::array<std::optional<TextureRequest>*, 2> texture_requests = { &m_desc.src_request,
                                                                       &m_desc.dst_request };
    for (usize i = 0; i < textures.size(); i++) {
        auto& tex_name = textures[i];
        if (tex_name.empty()) continue;

        ImageParameters img;
        if (IsSpecTex(tex_name)) {
            auto& rt = scene.renderTargets.at(tex_name);
            auto  request =
                texture_requests[i]->value_or(MakeRenderTargetTextureRequest(tex_name, rt));
            auto opt = resources.EnsureTexture(request);
            if (opt.has_value())
                img = opt.value();
            else
                rstd_error("query image from cache failed");
        } else {
            rstd_error("can't copy image source");
            return;
        }
        *vk_textures[i] = img;
    }

    for (auto& tex : releaseTexs()) {
        resources.MarkShareReady(tex);
    }

    setPrepared();
};
void CopyPass::execute(const Device& device, RenderingResources& rr) {
    auto& cmd = rr.command;
    auto& src = m_desc.vk_src;
    auto& dst = m_desc.vk_dst;

    if (! (src.handle && dst.handle)) {
        rstd_assert(src.handle && dst.handle);
        return;
    }

    VkImageSubresourceRange srang {
        .aspectMask     = VK_IMAGE_ASPECT_COLOR_BIT,
        .baseMipLevel   = 0,
        .levelCount     = 1,
        .baseArrayLayer = 0,
        .layerCount     = 1,

    };
    VkImageCopy copy {
        .srcSubresource =
            VkImageSubresourceLayers {
                .aspectMask     = srang.aspectMask,
                .mipLevel       = 0,
                .baseArrayLayer = 0,
                .layerCount     = 1,
            },
        .dstSubresource =
            VkImageSubresourceLayers {
                .aspectMask     = srang.aspectMask,
                .mipLevel       = 0,
                .baseArrayLayer = 0,
                .layerCount     = 1,
            },
        .extent = { src.extent.width, src.extent.height, 1 },
    };
    {
        VkImageMemoryBarrier in_bar {
            .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .pNext            = nullptr,
            .srcAccessMask    = VK_ACCESS_MEMORY_READ_BIT,
            .dstAccessMask    = VK_ACCESS_TRANSFER_READ_BIT,
            .oldLayout        = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .newLayout        = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .image            = src.handle,
            .subresourceRange = srang,
        };
        VkImageMemoryBarrier out_bar {
            .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .pNext            = nullptr,
            .srcAccessMask    = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask    = VK_ACCESS_TRANSFER_WRITE_BIT,
            .oldLayout        = VK_IMAGE_LAYOUT_UNDEFINED,
            .newLayout        = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .image            = dst.handle,
            .subresourceRange = srang,
        };

        cmd.PipelineBarrier(VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT,
                            VK_PIPELINE_STAGE_TRANSFER_BIT,
                            VK_DEPENDENCY_BY_REGION_BIT,
                            {},
                            {},
                            std::array { in_bar, out_bar });
    }
    cmd.CopyImage(src.handle,
                  VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                  dst.handle,
                  VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                  copy);
    {
        VkImageMemoryBarrier in_bar {
            .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .pNext            = nullptr,
            .srcAccessMask    = VK_ACCESS_TRANSFER_READ_BIT,
            .dstAccessMask    = VK_ACCESS_MEMORY_READ_BIT,
            .oldLayout        = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
            .newLayout        = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .image            = src.handle,
            .subresourceRange = srang,
        };
        VkImageMemoryBarrier out_bar {
            .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
            .pNext            = nullptr,
            .srcAccessMask    = VK_ACCESS_TRANSFER_WRITE_BIT,
            .dstAccessMask    = VK_ACCESS_SHADER_READ_BIT,
            .oldLayout        = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
            .newLayout        = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            .image            = dst.handle,
            .subresourceRange = srang,
        };

        cmd.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                            VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                            VK_DEPENDENCY_BY_REGION_BIT,
                            {},
                            {},
                            std::array { in_bar, out_bar });
    }

    if (dst.mipmap_level > 1) {
        device.tex_cache().RecGenerateMipmaps(cmd, dst);
    }
};
void CopyPass::destory(const Device&, RenderingResources&) {}
