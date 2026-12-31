//
//  MetalOutput.mm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "MetalResources.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <iomanip>

namespace mirage::metal {
namespace {

id<MTLTexture> Intermediate(id<MTLDevice> device, id<MTLTexture> target, MTLPixelFormat format,
                            MTLTextureUsage usage) {
    auto descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
        width:target.width height:target.height mipmapped:NO];
    descriptor.usage = usage | MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    descriptor.storageMode = MTLStorageModePrivate;
    descriptor.allowGPUOptimizedContents = NO;
    return [device newTextureWithDescriptor:descriptor];
}

bool Download(id<MTLCommandBuffer> buffer, id<MTLTexture> image, id<MTLBuffer> data, size_t stride) {
    if (!data || image.framebufferOnly) return false;
    auto encoder = [buffer blitCommandEncoder];
    if (!encoder) return false;
    [encoder copyFromTexture:image sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                  sourceSize:MTLSizeMake(image.width, image.height, 1) toBuffer:data
           destinationOffset:0 destinationBytesPerRow:stride destinationBytesPerImage:stride * image.height];
    [encoder endEncoding];
    return true;
}

}

id<MTLTexture> Device::Impl::upscale(id<MTLCommandBuffer> buffer, id<MTLTexture> src,
                                     id<MTLTexture> destination) {
    if ((src.width >= destination.width && src.height >= destination.height) ||
        src.width > destination.width || src.height > destination.height ||
        ![MTLFXSpatialScalerDescriptor supportsDevice:device]) return nil;
    std::array<NSUInteger, 5> key { src.width, src.height, src.pixelFormat,
                                    destination.width, destination.height };
    if (!scalers.contains(key)) {
        if (scalers.size() >= 4) scalers.clear();
        auto& item = scalers[key];
        auto desc = [MTLFXSpatialScalerDescriptor new];
        desc.colorTextureFormat = src.pixelFormat;
        desc.outputTextureFormat = MTLPixelFormatBGRA8Unorm;
        desc.inputWidth = src.width;
        desc.inputHeight = src.height;
        desc.outputWidth = destination.width;
        desc.outputHeight = destination.height;
        desc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
        item.scaler = [desc newSpatialScalerWithDevice:device];
        if (item.scaler && (src.usage & item.scaler.colorTextureUsage) == item.scaler.colorTextureUsage) {
            item.output = Intermediate(device, destination, desc.outputTextureFormat,
                                       item.scaler.outputTextureUsage);
        }
        std::fprintf(stderr, "MetalFX Spatial %s (%lux%lu -> %lux%lu)\n",
                     item.output ? "active" : "unavailable, using linear sampling", src.width, src.height,
                     destination.width, destination.height);
    }
    auto& item = scalers.at(key);
    if (!item.output) return nil;
    item.scaler.colorTexture = src;
    item.scaler.outputTexture = item.output;
    [item.scaler encodeToCommandBuffer:buffer];
    return item.output;
}

bool Device::Impl::present(id<MTLCommandBuffer> buffer, const Frame& frame, Resources& resources,
                           bool capture) {
    for (const auto& output : frame.outputs) {
        auto* layer = (__bridge CAMetalLayer*)output.layer.get();
        if (!layer || layer.device.registryID != device.registryID) continue;
        const auto size = layer.drawableSize;
        id<CAMetalDrawable> drawable = size.width >= 1 && size.height >= 1 ? [layer nextDrawable] : nil;
        if (!drawable || !drawable.texture) {
            if (frame.waiting_for_drawable && output.prepared) *frame.waiting_for_drawable = true;
            continue;
        }
        auto target = drawable.texture;
        auto source = frame.result->value;
        auto scaled = output.metalfx ? upscale(buffer, source, target) : nil;
        if (scaled) source = scaled;
        if (capture) {
            if (!scaled) {
                auto image = Intermediate(device, target, target.pixelFormat, MTLTextureUsageRenderTarget);
                if (!image || !copy(buffer, source, image)) return false;
                source = image;
            }
            captureImage(buffer, source, diagnostics + "/present.ppm", "", resources);
            std::ofstream(diagnostics + "/presentation.json")
                << "{\"backend\":\"" << (imported_queue ? "vulkan" : "metal")
                << "\",\"metalfx_requested\":" << (output.metalfx ? "true" : "false")
                << ",\"metalfx_presenter\":" << (scaled ? "true" : "false")
                << ",\"width\":" << target.width << ",\"height\":" << target.height << "}\n";
        }
        if (!copy(buffer, source, target)) return false;
        if (output.prepared) resources.prepared.push_back(output.prepared);
        if (output.presented) {
            auto notify = output.presented;
            [drawable addPresentedHandler:^(id<MTLDrawable> item) {
                if (item.presentedTime > 0) notify();
            }];
        }
        [buffer presentDrawable:drawable];
    }
    return true;
}

bool Device::Impl::read(id<MTLCommandBuffer> buffer, id<MTLTexture> image, Slot& slot,
                        Readback readback, Resources& resources) {
    if (image.pixelFormat != MTLPixelFormatRGBA8Unorm || image.allowGPUOptimizedContents) {
        auto converted = Intermediate(device, image, MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget);
        if (!converted || !copy(buffer, image, converted, true)) return false;
        image = converted;
    }
    const size_t width = image.width, height = image.height, stride = Aligned(width * 4);
    if (slot.readback.length < stride * height)
        slot.readback = [device newBufferWithLength:stride * height options:MTLResourceStorageModeShared];
    auto data = slot.readback;
    if (!Download(buffer, image, data, stride)) return false;
    resources.completed.emplace_back([data, width, height, stride, readback = std::move(readback)] {
        auto* pixels = static_cast<uint8_t*>(data.contents);
        if (width * 4 != stride) {
            for (size_t y = 1; y < height; ++y)
                std::memmove(pixels + y * width * 4, pixels + y * stride, width * 4);
        }
        readback(pixels, static_cast<uint32_t>(width), static_cast<uint32_t>(height));
    });
    return true;
}

void Device::Impl::captureImage(id<MTLCommandBuffer> buffer, id<MTLTexture> image,
                                std::string path, std::string name, Resources& resources) {
    const bool hdr = image.pixelFormat == MTLPixelFormatRGBA16Float;
    const bool bgra = image.pixelFormat == MTLPixelFormatBGRA8Unorm;
    if (!hdr && !bgra && image.pixelFormat != MTLPixelFormatRGBA8Unorm) return;
    size_t width = image.width, height = image.height, stride = Aligned(width * (hdr ? 8 : 4));
    if (!name.empty() && resources.capture_bytes + stride * height > 256 * 1024 * 1024) return;
    if (protect_copies && image.allowGPUOptimizedContents) {
        auto staged = Intermediate(device, image, image.pixelFormat, MTLTextureUsageRenderTarget);
        if (!staged || !copy(buffer, image, staged, true)) return;
        image = staged;
    }
    auto data = [device newBufferWithLength:stride * height options:MTLResourceStorageModeShared];
    if (!Download(buffer, image, data, stride)) return;
    resources.capture_bytes += stride * height;
    resources.completed.emplace_back([=, number = frame_number] {
        std::ofstream file(name.empty() ? path : path + ".ppm", std::ios::binary);
        file << "P6\n" << width << " " << height << "\n255\n";
        size_t negative[4] {}, high[4] {}, invalid[4] {};
        double sums[4] {};
        std::vector<uint8_t> row(width * 3);
        for (size_t y = 0; y < height; ++y) {
            auto* pixels = static_cast<const uint8_t*>(data.contents) + y * stride;
            for (size_t x = 0; x < width; ++x) {
                for (unsigned c = 0; c < 4; ++c) {
                    const auto idx = x * 4 + (bgra && c < 3 ? 2 - c : c);
                    double value = hdr ? double(reinterpret_cast<const _Float16*>(pixels)[idx]) :
                                         double(pixels[idx]) / 255.0;
                    if (!std::isfinite(value)) { ++invalid[c]; value = 0; }
                    else {
                        sums[c] += value;
                        negative[c] += value < 0;
                        high[c] += value > 1;
                    }
                    if (c < 3) row[x * 3 + c] = uint8_t(std::clamp(value, 0.0, 1.0) * 255 + 0.5);
                }
            }
            file.write(reinterpret_cast<const char*>(row.data()), row.size());
        }
        if (name.empty()) return;
        std::ofstream metadata(path + ".json");
        metadata << "{\"shader\":" << std::quoted(name) << ",\"width\":" << width
            << ",\"height\":" << height << ",\"format\":\"" << (hdr ? "RGBA16F" : "RGBA8")
            << "\",\"frame\":" << number << ",\"channels\":[";
        for (unsigned c = 0; c < 4; ++c) {
            if (c) metadata << ",";
            metadata << "{\"nonfinite\":" << invalid[c] << ",\"negative\":" << negative[c]
                     << ",\"above_one\":" << high[c] << ",\"sum\":" << sums[c] << "}";
        }
        metadata << "]}\n";
    });
}

}
