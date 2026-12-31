//
//  MetalMedia.mm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "MetalResources.hpp"
#include <cstring>

namespace mirage::metal {
namespace {

id<MTLTexture> Plane(CVMetalTextureCacheRef cache, CVPixelBufferRef buffer, MTLPixelFormat format,
                     size_t plane, size_t width, size_t height, MTLTextureUsage usage,
                     Resources& resources) {
    CVMetalTextureRef ref = nullptr;
    auto attributes = (__bridge CFDictionaryRef)@{ (__bridge NSString*)kCVMetalTextureUsage: @(usage) };
    if (!cache || !width || !height ||
        CVMetalTextureCacheCreateTextureFromImage(nullptr, cache, buffer, attributes, format,
                                                 width, height, plane, &ref) != kCVReturnSuccess ||
        !ref) return nil;
    resources.planes.push_back(Resources::Plane(ref));
    return CVMetalTextureGetTexture(ref);
}

struct Matrix { float red[4], green[4], blue[4], offset[4]; };

Matrix Conversion(unsigned space, bool full, bool ten) {
    const float units = ten ? 65535.0f / 64.0f : 255.0f;
    const float scale = ten ? 4.0f : 1.0f;
    const float y = units / (full ? (ten ? 1023.0f : 255.0f) : 219.0f * scale);
    const float c = full ? y : units / (224.0f * scale);
    const float center = -128.0f * scale / units;
    constexpr float weights[][4] = {
        { 1.5748f, -0.18732f, -0.46812f, 1.85563f },
        { 1.402f, -0.34414f, -0.71414f, 1.772f },
        { 1.4746f, -0.16455f, -0.57135f, 1.8814f }
    };
    const auto& m = weights[space <= 2 ? space : 0];
    return { { y, 0, m[0] * c, 0 }, { y, m[1] * c, m[2] * c, 0 }, { y, m[3] * c, 0, 0 },
             { full ? 0.0f : -16.0f * scale / units, center, center, 0 } };
}

id<MTLTexture> SoftwarePlane(id<MTLDevice> device, MTLPixelFormat format, size_t w, size_t h) {
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = MTLTextureUsageShaderRead;
    return [device newTextureWithDescriptor:desc];
}

}

bool Device::Impl::convert(id<MTLCommandBuffer> buffer, const Video& video, id<MTLBuffer> __strong& data,
                           Resources& resources) {
    if (!video_pipeline) {
        NSError* error = nil;
        video_pipeline = [device newComputePipelineStateWithFunction:[builtin newFunctionWithName:@"decode_video"]
                                                              error:&error];
        if (!video_pipeline) {
            tracker->fail(error.localizedDescription.UTF8String ?: "video pipeline unavailable");
            return false;
        }
    }
    auto& image = *video.output;
    unsigned space = video.space;
    bool full = video.range == 1, ten = false;
    id<MTLTexture> y = nil, uv = nil;
    if (video.pixel_buffer) {
        auto pixels = static_cast<CVPixelBufferRef>(video.pixel_buffer.get());
        if (CVPixelBufferGetPlaneCount(pixels) != 2) return false;
        switch (CVPixelBufferGetPixelFormatType(pixels)) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: full = false; break;
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: full = true; break;
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: full = false; ten = true; break;
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: full = true; ten = true; break;
        default: return false;
        }
        auto matrix = CVBufferCopyAttachment(pixels, kCVImageBufferYCbCrMatrixKey, nullptr);
        if (matrix) {
            if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)) space = 0;
            if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4)) space = 1;
            if (CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020)) space = 2;
            CFRelease(matrix);
        }
        resources.retained.push_back(video.pixel_buffer);
        auto plane = [&](size_t i, MTLPixelFormat format) {
            auto width = CVPixelBufferGetWidthOfPlane(pixels, i);
            auto height = CVPixelBufferGetHeightOfPlane(pixels, i);
            if (CVPixelBufferGetBytesPerRowOfPlane(pixels, i) < width * (ten ? 2 : 1) * (i + 1))
                return id<MTLTexture>(nil);
            return Plane(tracker->cv_cache, pixels, format, i, width, height, MTLTextureUsageShaderRead, resources);
        };
        y = plane(0, ten ? MTLPixelFormatR16Unorm : MTLPixelFormatR8Unorm);
        uv = plane(1, ten ? MTLPixelFormatRG16Unorm : MTLPixelFormatRG8Unorm);
        if (!y || !uv) return false;
    } else {
        size_t width = video.width, height = video.height, stride = Aligned(width);
        if (!width || !height || (width & 1) || (height & 1) ||
            video.planes.size() < width * height * 3 / 2) return false;
        if (image.video_y.width != width || image.video_y.height != height || !image.video_uv) {
            image.video_y = SoftwarePlane(device, MTLPixelFormatR8Unorm, width, height);
            image.video_uv = SoftwarePlane(device, MTLPixelFormatRG8Unorm, width / 2, height / 2);
        }
        y = image.video_y;
        uv = image.video_uv;
        if (!y || !uv) return false;
        const size_t length = stride * height * 3 / 2;
        if (data.length < length)
            data = [device newBufferWithLength:length options:MTLResourceStorageModeShared |
                                                              MTLResourceCPUCacheModeWriteCombined];
        if (!data) return false;
        auto* dst = static_cast<uint8_t*>(data.contents);
        if (stride == width) {
            std::memcpy(dst, video.planes.data(), length);
        } else {
            for (size_t row = 0; row < height * 3 / 2; ++row)
                std::memcpy(dst + stride * row, video.planes.data() + width * row, width);
        }
        auto blitter = [buffer blitCommandEncoder];
        if (!blitter) return false;
        [blitter copyFromBuffer:data sourceOffset:0 sourceBytesPerRow:stride sourceBytesPerImage:stride * height
                     sourceSize:MTLSizeMake(width, height, 1) toTexture:y destinationSlice:0
               destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blitter copyFromBuffer:data sourceOffset:stride * height sourceBytesPerRow:stride
            sourceBytesPerImage:stride * height / 2 sourceSize:MTLSizeMake(width / 2, height / 2, 1)
                      toTexture:uv destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blitter endEncoding];
    }
    auto matrix = Conversion(space, full, ten);
    auto encoder = [buffer computeCommandEncoder];
    if (!encoder) return false;
    [encoder setComputePipelineState:video_pipeline];
    [encoder setTexture:y atIndex:0];
    [encoder setTexture:uv atIndex:1];
    [encoder setTexture:image.value atIndex:2];
    [encoder setBytes:&matrix length:sizeof(matrix) atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake((image.value.width + 7) / 8, (image.value.height + 7) / 8, 1)
            threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [encoder endEncoding];
    image.initialized = true;
    return true;
}

bool Device::Impl::writeVideo(id<MTLCommandBuffer> buffer, const Frame& frame, Resources& resources) {
    auto pixels = static_cast<CVPixelBufferRef>(frame.pixel_buffer.get());
    if (CVPixelBufferGetPixelFormatType(pixels) != kCVPixelFormatType_32BGRA) return false;
    resources.retained.push_back(frame.pixel_buffer);
    auto target = Plane(tracker->cv_cache, pixels, MTLPixelFormatBGRA8Unorm, 0, CVPixelBufferGetWidth(pixels),
                        CVPixelBufferGetHeight(pixels), MTLTextureUsageRenderTarget, resources);
    return target && copy(buffer, frame.result->value, target);
}

}
