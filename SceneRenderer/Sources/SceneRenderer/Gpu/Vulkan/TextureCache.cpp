module;

#include "Gpu/Metal/MetalDevice.hpp"
#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.h>
#include <rstd/macro.hpp>
#include "vk_mem_alloc.h"

#include "Utils/AutoDeletor.hpp"
#include "vvk/macros.hpp"

#include <cmath>
#include <limits>
#include <unordered_set>
#include <unistd.h>

module sr.vulkan;
import sr.core;
import rstd.log;
import rstd.cppstd;

import sr.types;
import sr.video_source;
import wavsen.video;

using namespace sr;
using namespace sr::vulkan;

namespace sr
{
namespace vulkan
{
VkFormat ToVkType(TextureFormat tf) {
    switch (tf) {
    case TextureFormat::BC1: return VK_FORMAT_BC1_RGBA_UNORM_BLOCK;
    case TextureFormat::BC2: return VK_FORMAT_BC2_UNORM_BLOCK;
    case TextureFormat::BC3: return VK_FORMAT_BC3_UNORM_BLOCK;
    case TextureFormat::BC7: return VK_FORMAT_BC7_UNORM_BLOCK;
    case TextureFormat::R8: return VK_FORMAT_R8_UNORM;
    case TextureFormat::RG8: return VK_FORMAT_R8G8_UNORM;
    case TextureFormat::RGB8: return VK_FORMAT_R8G8B8_UNORM;
    case TextureFormat::RGBA8: return VK_FORMAT_R8G8B8A8_UNORM;
    case TextureFormat::RGBA16F: return VK_FORMAT_R16G16B16A16_SFLOAT;
    case TextureFormat::D32F: return VK_FORMAT_D32_SFLOAT;
    default: rstd_assert(false); return VK_FORMAT_R8G8B8A8_UNORM;
    }
}

VkSamplerAddressMode ToVkType(sr::TextureWrap sam) {
    using namespace sr;
    switch (sam) {
    case TextureWrap::CLAMP_TO_EDGE: return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
    case TextureWrap::REPEAT:
    default: return VK_SAMPLER_ADDRESS_MODE_REPEAT;
    }
}
VkFilter ToVkType(sr::TextureFilter sam) {
    using namespace sr;
    switch (sam) {
    case TextureFilter::LINEAR: return VK_FILTER_LINEAR;
    case TextureFilter::NEAREST:
    default: return VK_FILTER_NEAREST;
    }
}
} // namespace vulkan
} // namespace sr

namespace
{
VkSamplerCreateInfo GenSamplerInfo(TextureKey key) {
    auto& sam = key.sample;

    VkSamplerCreateInfo sampler_info { .sType            = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
                                       .pNext            = nullptr,
                                       .magFilter        = ToVkType(sam.magFilter),
                                       .minFilter        = (ToVkType(sam.minFilter)),
                                       .mipmapMode       = VK_SAMPLER_MIPMAP_MODE_LINEAR,
                                       .addressModeU     = (ToVkType(sam.wrapS)),
                                       .addressModeV     = (ToVkType(sam.wrapT)),
                                       .addressModeW     = (ToVkType(sam.wrapT)),
                                       .anisotropyEnable = (false),
                                       .maxAnisotropy    = (1.0f),
                                       .compareEnable    = (false),
                                       .compareOp        = VK_COMPARE_OP_NEVER,
                                       .minLod           = (0.0f),
                                       .maxLod = (float)std::max(1u, key.mipmap_level),
                                       .borderColor      = VK_BORDER_COLOR_INT_OPAQUE_BLACK,
                                       .unnormalizedCoordinates = (false) };
    return sampler_info;
}

std::optional<vvk::DeviceMemory> AllocateMemory(const vvk::Device& device, vvk::PhysicalDevice gpu,
                                                VkMemoryRequirements  reqs,
                                                VkMemoryPropertyFlags property,
                                                void*                 pNext = nullptr) {
    VkPhysicalDeviceMemoryProperties pros = gpu.GetMemoryProperties().memoryProperties;
    for (uint32_t i = 0; i < pros.memoryTypeCount; ++i) {
        if ((reqs.memoryTypeBits & (1 << i)) && (pros.memoryTypes[i].propertyFlags & property)) {
            VkMemoryAllocateInfo memory_allocate_info { .sType =
                                                            VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                                        .pNext           = pNext,
                                                        .allocationSize  = reqs.size,
                                                        .memoryTypeIndex = i };
            vvk::DeviceMemory    mem;
            VkResult             res = device.AllocateMemory(memory_allocate_info, mem);
            if (res == VK_SUCCESS) {
                return mem;
            } else {
                VVK_CHECK(res);
                return std::nullopt;
            }
        }
    }
    rstd_error("vulkan allocate memory failed, no memory match requires");
    return std::nullopt;
}

inline std::optional<VmaImageParameters>
CreateImage(const Device& device, VkExtent3D extent, u32 miplevel, VkFormat format,
            VkSamplerCreateInfo sampler_info, VkImageUsageFlags usage,
            VmaMemoryUsage        mem_usage = VMA_MEMORY_USAGE_GPU_ONLY,
            VkSampleCountFlagBits samples   = VK_SAMPLE_COUNT_1_BIT) {
    VmaImageParameters image;
    do {
        // Multisample images can't have mipmaps; force levelCount=1 and
        // restrict usage to color attachment (no transfer/sampled needed
        // since the resolved sibling carries the readable copy).
        if (samples != VK_SAMPLE_COUNT_1_BIT) {
            miplevel = 1;
            if ((usage & VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) == 0)
                usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
        }
        const bool metal_export =
            device.supportExt("VK_EXT_metal_objects") &&
            (usage & VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) == 0;
        VkExportMetalObjectCreateInfoEXT metal_image_export {
            .sType            = VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECT_CREATE_INFO_EXT,
            .pNext            = nullptr,
            .exportObjectType = VK_EXPORT_METAL_OBJECT_TYPE_METAL_TEXTURE_BIT_EXT,
        };
        VkImageCreateInfo info {
            .sType                 = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            .pNext                = metal_export ? &metal_image_export : nullptr,
            .imageType             = VK_IMAGE_TYPE_2D,
            .format                = format,
            .extent                = extent,
            .mipLevels             = miplevel,
            .arrayLayers           = 1,
            .samples               = samples,
            .tiling                = VK_IMAGE_TILING_OPTIMAL,
            .usage                 = usage,
            .sharingMode           = VK_SHARING_MODE_EXCLUSIVE,
            .queueFamilyIndexCount = 0,
            .initialLayout         = VK_IMAGE_LAYOUT_UNDEFINED,
        };
        image.extent = info.extent;
        VmaAllocationCreateInfo vma_info {};
        vma_info.usage = mem_usage;
        VVK_CHECK_ACT(break,
                      vvk::CreateImage(device.vma_allocator(), info, vma_info, image.handle));

        image.mipmap_level = miplevel;
        {
            const bool depth_usage = (usage & VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT) != 0;
            VkExportMetalObjectCreateInfoEXT metal_view_export {
                .sType            = VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECT_CREATE_INFO_EXT,
                .pNext            = nullptr,
                .exportObjectType = VK_EXPORT_METAL_OBJECT_TYPE_METAL_TEXTURE_BIT_EXT,
            };
            VkImageViewCreateInfo createinfo {
                .sType    = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                .pNext    = metal_export ? &metal_view_export : nullptr,
                .image    = *image.handle,
                .viewType = VK_IMAGE_VIEW_TYPE_2D,
                .format   = format,
                .subresourceRange =
                    VkImageSubresourceRange {
                        .aspectMask =
                            depth_usage ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT,
                        .baseMipLevel   = 0,
                        .levelCount     = miplevel,
                        .baseArrayLayer = 0,
                        .layerCount     = 1,
                    },
            };
            VVK_CHECK_ACT(break, device.handle().CreateImageView(createinfo, image.view));
        }
        VVK_CHECK_ACT(break, device.handle().CreateSampler(sampler_info, image.sampler));
        return image;
    } while (false);
    /*
    if (result != vk::Result::eSuccess) {
        device.DestroyImageParameters(image);
    }
    */
    return std::nullopt;
}

std::uint32_t MipExtent(std::uint32_t base, std::uint32_t level) {
    return level >= 32 ? 1u : std::max(1u, base >> level);
}

void RecordQueuedImageUpload(vvk::CommandBuffer& cmd, const ImageParameters& image,
                             VkBuffer buffer, VkDeviceSize buffer_offset,
                             VkOffset3D image_offset, VkExtent3D image_extent,
                             VkImageLayout old_layout, VkImageLayout final_layout,
                             std::uint32_t mip_level) {
    const auto mip_width  = MipExtent(image.extent.width, mip_level);
    const auto mip_height = MipExtent(image.extent.height, mip_level);
    if (image.handle == VK_NULL_HANDLE || buffer == VK_NULL_HANDLE || image_extent.width == 0 ||
        image_extent.height == 0 || mip_level >= image.mipmap_level ||
        image_offset.x < 0 || image_offset.y < 0 ||
        static_cast<std::uint64_t>(image_offset.x) + image_extent.width > mip_width ||
        static_cast<std::uint64_t>(image_offset.y) + image_extent.height > mip_height)
        return;

    VkImageSubresourceRange range {
        .aspectMask     = VK_IMAGE_ASPECT_COLOR_BIT,
        .baseMipLevel   = mip_level,
        .levelCount     = 1,
        .baseArrayLayer = 0,
        .layerCount     = 1,
    };
    VkImageMemoryBarrier to_xfer {
        .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask    = old_layout == VK_IMAGE_LAYOUT_UNDEFINED
                                ? 0u
                                : VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                                      VK_ACCESS_TRANSFER_WRITE_BIT | VK_ACCESS_SHADER_READ_BIT,
        .dstAccessMask    = VK_ACCESS_TRANSFER_WRITE_BIT,
        .oldLayout        = old_layout,
        .newLayout        = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .image            = image.handle,
        .subresourceRange = range,
    };
    cmd.PipelineBarrier(old_layout == VK_IMAGE_LAYOUT_UNDEFINED
                            ? VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT
                            : VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT |
                                  VK_PIPELINE_STAGE_TRANSFER_BIT |
                                  VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                        VK_PIPELINE_STAGE_TRANSFER_BIT,
                        VK_DEPENDENCY_BY_REGION_BIT,
                        to_xfer);

    VkBufferImageCopy region {
        .bufferOffset = buffer_offset,
        .imageSubresource =
            VkImageSubresourceLayers {
                .aspectMask     = VK_IMAGE_ASPECT_COLOR_BIT,
                .mipLevel       = mip_level,
                .baseArrayLayer = 0,
                .layerCount     = 1,
            },
        .imageOffset = image_offset,
        .imageExtent = image_extent,
    };
    cmd.CopyBufferToImage(buffer,
                          image.handle,
                          VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                          region);

    VkImageMemoryBarrier to_shader {
        .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask    = VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask    = VK_ACCESS_SHADER_READ_BIT,
        .oldLayout        = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .newLayout        = final_layout,
        .image            = image.handle,
        .subresourceRange = range,
    };
    cmd.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                        VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                        VK_DEPENDENCY_BY_REGION_BIT,
                        to_shader);
}

void RecordQueuedImageInitialization(vvk::CommandBuffer& cmd, const ImageParameters& image,
                                     VkImageLayout final_layout, VkImageAspectFlags aspect,
                                     bool clear_color) {
    if (image.handle == VK_NULL_HANDLE) return;

    const VkImageLayout intermediate =
        clear_color ? VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL : final_layout;
    VkAccessFlags dst_access = 0;
    VkPipelineStageFlags dst_stage = VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
    if (clear_color) {
        dst_access = VK_ACCESS_TRANSFER_WRITE_BIT;
        dst_stage  = VK_PIPELINE_STAGE_TRANSFER_BIT;
    } else if (final_layout == VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL) {
        dst_access = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT |
                     VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dst_stage = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT |
                    VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
    } else if (final_layout == VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL) {
        dst_access = VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
        dst_stage  = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
    } else {
        dst_access = VK_ACCESS_SHADER_READ_BIT;
        dst_stage  = VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT;
    }

    VkImageSubresourceRange range {
        .aspectMask     = aspect,
        .baseMipLevel   = 0,
        .levelCount     = image.mipmap_level,
        .baseArrayLayer = 0,
        .layerCount     = 1,
    };
    VkImageMemoryBarrier initialize {
        .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask    = 0,
        .dstAccessMask    = dst_access,
        .oldLayout        = VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout        = intermediate,
        .image            = image.handle,
        .subresourceRange = range,
    };
    cmd.PipelineBarrier(VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                        dst_stage,
                        VK_DEPENDENCY_BY_REGION_BIT,
                        initialize);

    if (! clear_color) return;
    VkClearColorValue clear { .float32 = { 0.0f, 0.0f, 0.0f, 1.0f } };
    cmd.ClearColorImage(image.handle, intermediate, &clear, range);
    VkImageMemoryBarrier ready {
        .sType            = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask    = VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask    = VK_ACCESS_SHADER_READ_BIT,
        .oldLayout        = intermediate,
        .newLayout        = final_layout,
        .image            = image.handle,
        .subresourceRange = range,
    };
    cmd.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                        VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                        VK_DEPENDENCY_BY_REGION_BIT,
                        ready);
}
} // namespace

std::size_t TextureKey::HashValue(const TextureKey& k) {
    std::size_t seed { 0 };
    utils::hash_combine(seed, k.width);
    utils::hash_combine(seed, k.height);
    utils::hash_combine(seed, (int)k.usage);
    utils::hash_combine(seed, (int)k.format);
    utils::hash_combine(seed, (int)k.mipmap_level);

    utils::hash_combine(seed, (int)k.sample.wrapS);
    utils::hash_combine(seed, (int)k.sample.wrapT);
    utils::hash_combine(seed, (int)k.sample.magFilter);
    utils::hash_combine(seed, (int)k.samples);
    utils::hash_combine(seed, (int)k.sample.minFilter);
    utils::hash_combine(seed, k.image_usage);
    return seed;
}

std::optional<VmaImageParameters>
TextureCache::CreateRenderTargetTex(uint32_t width, uint32_t height, VkFormat format) {
    VkSamplerCreateInfo sampler_info {
        .sType                   = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        .pNext                   = nullptr,
        .magFilter               = VK_FILTER_NEAREST,
        .minFilter               = VK_FILTER_NEAREST,
        .mipmapMode              = VK_SAMPLER_MIPMAP_MODE_NEAREST,
        .addressModeU            = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .addressModeV            = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .addressModeW            = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        .anisotropyEnable        = false,
        .maxAnisotropy           = 1.0f,
        .compareEnable           = false,
        .compareOp               = VK_COMPARE_OP_NEVER,
        .minLod                  = 0.0f,
        .maxLod                  = 1.0f,
        .borderColor             = VK_BORDER_COLOR_INT_OPAQUE_BLACK,
        .unnormalizedCoordinates = false,
    };
    VkExtent3D ext { width, height, 1 };
    return CreateImage(m_device,
                       ext,
                       /*miplevel=*/1u,
                       format,
                       sampler_info,
                       VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT |
                           VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT);
}

ImageSlotsRef TextureCache::CreateTex(Image& image,
                                      std::shared_ptr<VideoPlaybackState> playback) {
    if (exists(m_tex_map, image.key)) {
        return m_tex_map.at(image.key);
    }

    if (image.header.type == ImageType::VIDEO) {
        return CreateVideoTex(image, std::move(playback));
    }

    ImageSlots img_slots;
    const auto pending_begin = m_pending_uploads.size();
    auto fail = [&]() -> ImageSlotsRef {
        m_pending_uploads.erase(m_pending_uploads.begin() + (std::ptrdiff_t)pending_begin,
                                m_pending_uploads.end());
        return {};
    };

    img_slots.slots.resize(image.slots.size());

    auto& sam = image.header.sample;

    for (usize i = 0; i < image.slots.size(); i++) {
        auto& image_paras   = img_slots.slots[i];
        auto& image_slot    = image.slots[i];
        auto  mipmap_levels = image_slot.mipmaps.size();

        // check data
        if (image_slot.width <= 0 || image_slot.height <= 0 || mipmap_levels == 0)
            return fail();
        VkSamplerCreateInfo sampler_info {
            .sType                   = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .pNext                   = nullptr,
            .magFilter               = ToVkType(sam.magFilter),
            .minFilter               = (ToVkType(sam.minFilter)),
            .mipmapMode              = VK_SAMPLER_MIPMAP_MODE_LINEAR,
            .addressModeU            = (ToVkType(sam.wrapS)),
            .addressModeV            = (ToVkType(sam.wrapS)),
            .addressModeW            = (ToVkType(sam.wrapT)),
            .anisotropyEnable        = (false),
            .maxAnisotropy           = (1.0f),
            .compareEnable           = (false),
            .compareOp               = VK_COMPARE_OP_NEVER,
            .minLod                  = (0.0f),
            .maxLod                  = (float)mipmap_levels,
            .borderColor             = VK_BORDER_COLOR_INT_OPAQUE_BLACK,
            .unnormalizedCoordinates = (false),
        };
        VkFormat   format = ToVkType(image.header.format);
        VkExtent3D ext { (u32)image_slot.width, (u32)image_slot.height, 1 };

        if (auto opt = CreateImage(m_device,
                                   ext,
                                   (u32)mipmap_levels,
                                   format,
                                   sampler_info,
                                   VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT);
            opt.has_value()) {
            image_paras = std::move(opt.value());
            AssignImageGeneration(image_paras);
        } else {
            return fail();
        }

        // One staging allocation per texture instead of one per mip level.
        // Each level used to pay its own VMA create + map + memcpy + unmap,
        // which a texture-heavy scene ran into the thousands. The levels are
        // packed into a single buffer and addressed through the buffer_offset
        // that PendingImageUpload already carried.
        //
        // 16 bytes is at least as large as any block-compressed texel block
        // and is a multiple of 4, satisfying vkCmdCopyBufferToImage's
        // bufferOffset alignment rules for every format handled here.
        constexpr VkDeviceSize    upload_alignment = 16;
        std::vector<VkDeviceSize> mip_offsets(image_slot.mipmaps.size(), 0);
        VkDeviceSize              staging_size = 0;
        for (usize j = 0; j < image_slot.mipmaps.size(); j++) {
            auto& image_data = image_slot.mipmaps[j];
            const auto expected_width = MipExtent(static_cast<u32>(image_slot.width), j);
            const auto expected_height = MipExtent(static_cast<u32>(image_slot.height), j);
            if (image_data.size == 0 || image_data.data == nullptr || image_data.width <= 0 ||
                image_data.height <= 0 || static_cast<u32>(image_data.width) != expected_width ||
                static_cast<u32>(image_data.height) != expected_height) {
                return fail();
            }
            staging_size = (staging_size + upload_alignment - 1) / upload_alignment *
                           upload_alignment;
            mip_offsets[j] = staging_size;
            staging_size += (VkDeviceSize)image_data.size;
        }

        if (staging_size != 0) {
            VmaBufferParameters staging {};
            if (! CreateStagingBuffer(
                    m_device.vma_allocator(), (std::size_t)staging_size, staging)) {
                return fail();
            }
            {
                void* v_data { nullptr };
                VVK_CHECK_ACT(return fail(), staging.handle.MapMemory(&v_data));
                for (usize j = 0; j < image_slot.mipmaps.size(); j++) {
                    auto& image_data = image_slot.mipmaps[j];
                    std::memcpy(static_cast<std::uint8_t*>(v_data) + mip_offsets[j],
                                image_data.data.get(),
                                (std::size_t)image_data.size);
                }
                staging.handle.UnMapMemory();
            }

            const VkBuffer staging_handle = *staging.handle;
            for (usize j = 0; j < image_slot.mipmaps.size(); j++) {
                auto&              image_data = image_slot.mipmaps[j];
                PendingImageUpload up {};
                up.image         = ToImageParameters(image_paras);
                up.buffer        = staging_handle;
                up.buffer_offset = mip_offsets[j];
                up.image_extent  = VkExtent3D { (u32)image_data.width, (u32)image_data.height, 1 };
                up.old_layout    = VK_IMAGE_LAYOUT_UNDEFINED;
                up.final_layout  = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
                up.mip_level     = (std::uint32_t)j;
                // The allocation rides on the first level. Every upload for this
                // texture is retired together in ReleaseRecordedUploads, so no
                // level can outlive the buffer it reads from.
                if (j == 0) up.owned_stage = std::move(staging);
                m_pending_uploads.push_back(std::move(up));
            }
        }
    }
    m_tex_map[image.key] = std::move(img_slots);
    return m_tex_map[image.key];
}

std::optional<VmaImageParameters> TextureCache::CreateTex(TextureKey tex_key) {
    VmaImageParameters image_paras;
    do {
        VkSamplerCreateInfo sam_info = GenSamplerInfo(tex_key);
        VkFormat            format   = ToVkType(tex_key.format);
        VkExtent3D          ext { (u32)tex_key.width, (u32)tex_key.height, 1 };
        const bool          depth_usage = tex_key.usage == TexUsage::DEPTH;
        VkImageUsageFlags   usage =
            depth_usage ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT : tex_key.image_usage;

        if (auto opt = CreateImage(m_device,
                                   ext,
                                   tex_key.mipmap_level,
                                   format,
                                   sam_info,
                                   usage,
                                   VMA_MEMORY_USAGE_GPU_ONLY,
                                   tex_key.samples);
            opt.has_value()) {
            image_paras = std::move(opt.value());
            AssignImageGeneration(image_paras);
        } else
            break;

        // Defer the transition into the first frame command buffer. All graph
        // resources are prepared before that buffer is recorded, so this
        // removes one queue submit + vkDeviceWaitIdle per render target while
        // preserving the exact layout expected by the first pass.
        const VkImageLayout initial_layout =
            depth_usage ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL
            : tex_key.samples == VK_SAMPLE_COUNT_1_BIT
                ? VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
                : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
        m_pending_initializations.push_back(PendingImageInitialization {
            .image        = ToImageParameters(image_paras),
            .final_layout = initial_layout,
            .aspect       = depth_usage ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT,
        });
        return image_paras;
    } while (false);
    return std::nullopt;
}

void* sr::vulkan::ExportMetalTexture(const Device& device, const ImageParameters& image) {
    auto export_metal_objects = device.handle().Dispatch().vkExportMetalObjectsEXT;
    if (export_metal_objects == nullptr || image.handle == VK_NULL_HANDLE ||
        image.view == VK_NULL_HANDLE)
        return nullptr;

    VkExportMetalTextureInfoEXT texture_info {
        .sType      = VK_STRUCTURE_TYPE_EXPORT_METAL_TEXTURE_INFO_EXT,
        .pNext      = nullptr,
        .image      = VK_NULL_HANDLE,
        .imageView  = image.view,
        .bufferView = VK_NULL_HANDLE,
        .plane      = VK_IMAGE_ASPECT_PLANE_0_BIT,
        .mtlTexture = nullptr,
    };
    VkExportMetalObjectsInfoEXT export_info {
        .sType = VK_STRUCTURE_TYPE_EXPORT_METAL_OBJECTS_INFO_EXT,
        .pNext = &texture_info,
    };
    export_metal_objects(*device.handle(), &export_info);
    return reinterpret_cast<void*>(texture_info.mtlTexture);
}

struct TextureCache::VideoRegistry {
    struct Slot {
        std::string key;
        uint64_t active_epoch {};
        std::unique_ptr<media::VideoSource> source;
        mirage::metal::Image output;
        bool tracked {};
    };
    mirage::metal::Device* device {};
    bool hardware {}, manual {};
    std::vector<Slot> slots;
    std::vector<ImageParameters> initializations;
    std::vector<mirage::metal::Video> videos;
    std::vector<std::shared_ptr<wavsen::video::Frame>> frames;
};

void TextureCache::SetVideoOutput(mirage::metal::Device& output, bool hardware, bool manual) {
    m_video_registry = std::make_unique<VideoRegistry>();
    m_video_registry->device = &output;
    m_video_registry->hardware = hardware;
    m_video_registry->manual = manual;
}

ImageSlotsRef TextureCache::CreateVideoTex(Image& image, std::shared_ptr<VideoPlaybackState> playback) {
    if (!m_video_registry || image.slots.empty() || image.slots[0].mipmaps.empty()) return {};
    auto& registry = *m_video_registry;
    auto& mip = image.slots[0].mipmaps[0];
    if (!mip.videoStream || mip.videoSize <= 0 || mip.width <= 0 || mip.height <= 0) return {};
    VkExtent3D extent { (uint32_t(mip.width) + 1) & ~1u, (uint32_t(mip.height) + 1) & ~1u, 1 };
    TextureKey key { .width = mip.width, .height = mip.height, .sample = image.header.sample,
                     .mipmap_level = 1 };
    auto result = CreateImage(m_device, extent, 1, VK_FORMAT_R8G8B8A8_UNORM, GenSamplerInfo(key),
                              VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_SAMPLED_BIT);
    if (!result) return {};
    AssignImageGeneration(*result);
    const auto params = ToImageParameters(*result);
    VideoRegistry::Slot slot { .key = image.key, .active_epoch = m_video_activity_epoch };
    slot.output = registry.device->importTexture(ExportMetalTexture(m_device, params), slot.tracked);
    if (!slot.output) return {};
    slot.source = std::make_unique<media::VideoSource>(mip, std::move(playback), registry.hardware);
    registry.initializations.push_back(params);
    registry.slots.push_back(std::move(slot));
    auto& textures = m_tex_map[image.key];
    textures.slots.push_back(std::move(*result));
    return textures;
}

bool TextureCache::HasVideoInitializations() const {
    return m_video_registry && !m_video_registry->initializations.empty();
}

void TextureCache::RecordVideoInitializations(vvk::CommandBuffer& command) {
    for (const auto& image : m_video_registry->initializations)
        RecordQueuedImageInitialization(command, image, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                                         VK_IMAGE_ASPECT_COLOR_BIT, false);
    m_video_registry->initializations.clear();
}

bool TextureCache::PumpVideoTextures(double dt_seconds) {
    if (!m_video_registry || m_video_registry->slots.empty()) return true;
    auto& registry = *m_video_registry;
    registry.videos.clear();
    registry.frames.clear();
    bool tracked = true;
    for (auto& slot : registry.slots)
        if (slot.active_epoch == m_video_activity_epoch) slot.source->schedule(dt_seconds);
    for (auto& slot : registry.slots) {
        if (slot.active_epoch != m_video_activity_epoch) continue;
        if (!slot.source->prepare(registry.manual, slot.output, registry.videos, registry.frames)) {
            rstd_error("scene video unavailable: {}", slot.key);
            return false;
        }
        tracked &= slot.tracked;
    }
    if (registry.videos.empty()) return true;
    mirage::metal::Frame frame;
    frame.videos = registry.videos;
    if (!registry.device->submit(frame)) return false;
    if (!tracked) registry.device->wait();
    return true;
}

bool TextureCache::UploadFontAtlasRegion(const std::string& key, const std::uint8_t* atlas,
                                         std::uint32_t atlas_w, std::uint32_t x, std::uint32_t y,
                                         std::uint32_t w, std::uint32_t h) {
    if (w == 0 || h == 0) return true;
    auto it = m_tex_map.find(key);
    if (it == m_tex_map.end() || it->second.slots.empty()) return false;

    ImageParameters ip = ToImageParameters(it->second.slots[0]);

    // Tightly-packed staging buffer for the AABB. Allocating per-call keeps
    // this code path independent of the video-tex ring; atlas pumps are
    // small (a handful of glyphs per frame) so cost is negligible.
    const std::uint32_t bytes = w * h;
    VmaBufferParameters stage;
    if (! CreateStagingBuffer(m_device.vma_allocator(), bytes, stage)) return false;

    {
        void* v = nullptr;
        VVK_CHECK_BOOL_RE(stage.handle.MapMemory(&v));
        auto* dst = static_cast<std::uint8_t*>(v);
        for (std::uint32_t row = 0; row < h; ++row) {
            std::memcpy(dst + row * w, atlas + (y + row) * atlas_w + x, w);
        }
        stage.handle.UnMapMemory();
    }

    PendingImageUpload up {};
    up.image         = ip;
    up.buffer        = *stage.handle;
    up.image_offset  = VkOffset3D { (int32_t)x, (int32_t)y, 0 };
    up.image_extent  = VkExtent3D { w, h, 1 };
    up.owned_stage   = std::move(stage);
    m_pending_uploads.push_back(std::move(up));
    return true;
}

bool TextureCache::HasFontAtlasImage(const std::string& key) const {
    auto it = m_tex_map.find(key);
    return it != m_tex_map.end() && ! it->second.slots.empty();
}

TextureCache::TextureCache(const Device& device): m_device(device) {}

TextureCache::~TextureCache() {};

uint64_t TextureCache::nextImageGeneration() { return m_next_image_generation++; }

void TextureCache::AssignImageGeneration(VmaImageParameters& image) {
    image.generation = nextImageGeneration();
}

void TextureCache::BeginVideoTextureActivity() {
    ++m_video_activity_epoch;
    // Keep zero as the sentinel for a slot that has never been referenced by
    // a compiled render graph.
    if (m_video_activity_epoch == 0) ++m_video_activity_epoch;
}

void TextureCache::MarkVideoTextureActive(std::string_view key) {
    if (! m_video_registry) return;
    for (auto& slot : m_video_registry->slots) {
        if (slot.key == key) {
            slot.active_epoch = m_video_activity_epoch;
            return;
        }
    }
}

void TextureCache::Clear() {
    m_tex_map.clear();
    ClearTransientGraphResources();
    if (m_video_registry) {
        m_video_registry->slots.clear();
        m_video_registry->initializations.clear();
        m_video_registry->frames.clear();
        m_video_registry->videos.clear();
    }
    m_video_activity_epoch = 0;
    m_pending_initializations.clear();
    m_pending_uploads.clear();
    m_recorded_uploads.clear();
}

void TextureCache::RetainImportedTextures(std::span<const std::string> keys) {
    std::unordered_set<std::string> retained(keys.begin(), keys.end());
    // Hidden videos retain playback state and decoder position. Their activity
    // epoch already stops decoding; do not restart them as an image-cache eviction.
    if (m_video_registry)
        for (const auto& slot : m_video_registry->slots) retained.insert(slot.key);
    std::unordered_set<VkImage> retired_images;
    for (const auto& [key, texture] : m_tex_map) {
        if (retained.contains(key)) continue;
        for (const auto& image : texture.slots)
            retired_images.insert(ToImageParameters(image).handle);
    }
    std::erase_if(m_pending_initializations, [&](const auto& init) {
        return retired_images.contains(init.image.handle);
    });
    std::erase_if(m_pending_uploads, [&](const auto& upload) {
        return retired_images.contains(upload.image.handle);
    });
    for (auto it = m_tex_map.begin(); it != m_tex_map.end();) {
        if (! retained.contains(it->first))
            it = m_tex_map.erase(it);
        else
            ++it;
    }
}

void TextureCache::ClearTransientGraphResources() {
    // Pending transitions store non-owning VkImage handles. Remove only those
    // belonging to transient render targets before their VmaImage owners are
    // destroyed; imported texture/video initializations remain valid across a
    // graph-only rebuild.
    std::unordered_set<VkImage> transient_images;
    transient_images.reserve(m_query_texs.size());
    for (const auto& query : m_query_texs) {
        if (query) transient_images.insert(ToImageParameters(query->image).handle);
    }
    std::erase_if(m_pending_initializations, [&](const auto& init) {
        return transient_images.contains(init.image.handle);
    });
    m_query_map.clear();
    m_query_texs.clear();
}

void TextureCache::RecordPendingUploads(vvk::CommandBuffer& cmd) {
    for (const auto& init : m_pending_initializations) {
        RecordQueuedImageInitialization(
            cmd, init.image, init.final_layout, init.aspect, init.clear_color);
    }
    m_pending_initializations.clear();

    if (m_pending_uploads.empty()) return;
    for (const auto& up : m_pending_uploads) {
        RecordQueuedImageUpload(cmd,
                                up.image,
                                up.buffer,
                                up.buffer_offset,
                                up.image_offset,
                                up.image_extent,
                                up.old_layout,
                                up.final_layout,
                                up.mip_level);
    }
    std::move(m_pending_uploads.begin(),
              m_pending_uploads.end(),
              std::back_inserter(m_recorded_uploads));
    m_pending_uploads.clear();
}

void TextureCache::ReleaseRecordedUploads() { m_recorded_uploads.clear(); }

std::optional<ImageSlotsRef> TextureCache::FindImported(std::string_view key) const {
    auto it = m_tex_map.find(std::string(key));
    if (it == m_tex_map.end()) return std::nullopt;
    return ImageSlotsRef(it->second);
}

std::optional<ImageParameters> TextureCache::Query(std::string_view key, TextureKey content_hash,
                                                   bool persist) {
    std::string query_key(key);
    TexHash      tex_hash = TextureKey::HashValue(content_hash);

    if (auto it = m_query_map.find(query_key); it != m_query_map.end()) {
        auto& query = *(it->second);

        if (query.content_hash == tex_hash && (! persist || query.binding_count == 1)) {
            query.share_ready = false;
            query.persist     = query.persist || persist;
            return ToImageParameters(query.image);
        }
        m_query_map.erase(it);
        if (--query.binding_count == 0) {
            query.persist     = false;
            query.share_ready = true;
        }
    }

    if (! persist) {
        for (auto& query : m_query_texs) {
            const bool available = query->binding_count == 0 ||
                                   (m_allow_transient_aliasing && query->share_ready);
            if (! available || query->persist || query->content_hash != tex_hash) continue;

            query->share_ready = false;
            ++query->binding_count;
            m_query_map[std::move(query_key)] = query.get();

            return ToImageParameters(query->image);
        }
    }

    auto image = CreateTex(content_hash);
    if (! image) return std::nullopt;
    auto& query = *m_query_texs.emplace_back(std::make_unique<QueryTex>());
    query.binding_count = 1;
    query.content_hash  = tex_hash;
    query.persist      = persist;
    query.image        = std::move(*image);
    m_query_map[std::move(query_key)] = &query;
    return ToImageParameters(query.image);
}

void TextureCache::MarkShareReady(std::string_view key) {
    if (! m_allow_transient_aliasing) return;
    auto it = m_query_map.find(key);
    if (it != m_query_map.end() && ! it->second->persist) it->second->share_ready = true;
}

void TextureCache::RecGenerateMipmaps(vvk::CommandBuffer& cmd, const ImageParameters& image) const {
    VkImageMemoryBarrier barrier {
        .sType               = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .pNext               = nullptr,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image               = image.handle,
        .subresourceRange =
            VkImageSubresourceRange {
                .aspectMask     = VK_IMAGE_ASPECT_COLOR_BIT,
                .baseMipLevel   = 0,
                .levelCount     = 1,
                .baseArrayLayer = 0,
                .layerCount     = 1,
            },
    };
    /*
    cmd.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                        VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                        VK_DEPENDENCY_BY_REGION_BIT,
                        out_bar);
        */

    i32 mipWidth  = (i32)image.extent.width;
    i32 mipHeight = (i32)image.extent.height;

    for (unsigned i = 1; i < image.mipmap_level; i++) {
        barrier.subresourceRange.baseMipLevel = i - 1;
        barrier.oldLayout                     = i == 1 ? VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
                                                       : VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;

        barrier.newLayout     = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        barrier.srcAccessMask = i == 1 ? VK_ACCESS_SHADER_READ_BIT : VK_ACCESS_TRANSFER_WRITE_BIT;
        barrier.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;

        VkPipelineStageFlags src_stage =
            i == 1 ? VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT : VK_PIPELINE_STAGE_TRANSFER_BIT;
        cmd.PipelineBarrier(
            src_stage, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_DEPENDENCY_BY_REGION_BIT, barrier);

        barrier.subresourceRange.baseMipLevel = i;
        barrier.oldLayout                     = VK_IMAGE_LAYOUT_UNDEFINED;
        barrier.newLayout                     = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
        barrier.srcAccessMask                 = 0;
        barrier.dstAccessMask                 = VK_ACCESS_TRANSFER_WRITE_BIT;

        cmd.PipelineBarrier(VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                            VK_PIPELINE_STAGE_TRANSFER_BIT,
                            VK_DEPENDENCY_BY_REGION_BIT,
                            barrier);

        VkImageBlit blit {
            .srcSubresource =
                VkImageSubresourceLayers {
                    .aspectMask     = VK_IMAGE_ASPECT_COLOR_BIT,
                    .mipLevel       = i - 1,
                    .baseArrayLayer = 0,
                    .layerCount     = 1,
                },
            .srcOffsets = { VkOffset3D { 0, 0, 0 }, VkOffset3D { mipWidth, mipHeight, 1 } },
            .dstOffsets = { VkOffset3D { 0, 0, 0 },
                            VkOffset3D { mipWidth > 1 ? mipWidth / 2 : 1,
                                         mipHeight > 1 ? mipHeight / 2 : 1,
                                         1 } },
        };
        blit.dstSubresource =
            VkImageSubresourceLayers {
                .aspectMask     = blit.srcSubresource.aspectMask,
                .mipLevel       = blit.srcSubresource.mipLevel + 1,
                .baseArrayLayer = 0,
                .layerCount     = 1,
            },

        cmd.BlitImage(image.handle,
                      VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                      image.handle,
                      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                      blit,
                      VK_FILTER_LINEAR);

        barrier.subresourceRange.baseMipLevel = i - 1;
        barrier.oldLayout                     = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
        barrier.newLayout                     = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
        barrier.srcAccessMask                 = VK_ACCESS_TRANSFER_READ_BIT;
        barrier.dstAccessMask                 = VK_ACCESS_SHADER_READ_BIT;

        cmd.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                            VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                            VK_DEPENDENCY_BY_REGION_BIT,
                            barrier);

        if (mipWidth > 1) mipWidth /= 2;
        if (mipHeight > 1) mipHeight /= 2;
    }

    barrier.subresourceRange.baseMipLevel = image.mipmap_level - 1;
    barrier.oldLayout                     = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
    barrier.newLayout                     = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
    barrier.srcAccessMask                 = VK_ACCESS_TRANSFER_WRITE_BIT;
    barrier.dstAccessMask                 = VK_ACCESS_SHADER_READ_BIT;

    cmd.PipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                        VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
                        VK_DEPENDENCY_BY_REGION_BIT,
                        barrier);
}
