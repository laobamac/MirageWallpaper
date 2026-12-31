//
//  MetalResources.hpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#pragma once

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#import <CoreVideo/CoreVideo.h>

#include "MetalDevice.hpp"
#include <atomic>
#include <map>
#include <mutex>
#include <type_traits>
#include <utility>

namespace mirage::metal {

constexpr unsigned FirstVertexBuffer = 8;
constexpr size_t Aligned(size_t n) { return (n + 255) & ~size_t(255); }

struct Texture {
    id<MTLTexture> value;
    id<MTLSamplerState> sampler;
    bool initialized {}, mipmapped {}, mip_dirty {}, resolved_only {};
    id<MTLTexture> video_y, video_uv;
};

struct Buffer { id<MTLBuffer> value; };

struct Pipeline {
    id<MTLRenderPipelineState> state;
    MTLRenderPipelineDescriptor* descriptor;
    MTLPrimitiveType topology;
};

struct PipelineArchive {
    std::string root;
    NSURL* url;
    NSArray<MTLRenderPipelineDescriptor*>* descriptors;
    dispatch_group_t writes { dispatch_group_create() };

    ~PipelineArchive();
    id<MTLBinaryArchive> open(id<MTLDevice>, const std::map<PipelineKey, State>&);
    void stage(const std::map<PipelineKey, State>&);
    void publish(id<MTLDevice>);
};

struct Tracker {
    dispatch_group_t pending { dispatch_group_create() };
    CVMetalTextureCacheRef cv_cache {};
    std::atomic<bool> failed {};
    std::function<void(std::string)> failure;

    ~Tracker();
    void fail(std::string message);
    void complete(id<MTLCommandBuffer> buffer);
};

struct Functions {
    id<MTLFunction> vertex, fragment;
};

struct Scaler {
    id<MTLFXSpatialScaler> scaler;
    id<MTLTexture> output;
};

struct Resources {
    struct ReleasePlane {
        void operator()(CVMetalTextureRef plane) const noexcept { CFRelease(plane); }
    };
    using Plane = std::unique_ptr<std::remove_pointer_t<CVMetalTextureRef>, ReleasePlane>;

    size_t capture_bytes {};
    std::vector<std::shared_ptr<void>> retained;
    std::vector<Plane> planes;
    std::vector<std::function<void()>> prepared;
    std::vector<std::function<void()>> completed;

    void reset() {
        planes.clear();
        retained.clear();
        prepared.clear();
        completed.clear();
        capture_bytes = 0;
    }
};

struct Slot {
    dispatch_semaphore_t gate { dispatch_semaphore_create(1) };
    id<MTLBuffer> dynamic, readback;
    std::vector<id<MTLBuffer>> video_planes;
    std::shared_ptr<Resources> resources { std::make_shared<Resources>() };
};

struct Device::Impl {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    bool imported_queue {};
    MTLResourceOptions upload_options { MTLResourceStorageModeShared };
    id<MTLLibrary> builtin;
    MTLCompileOptions* precise_options;
    MTLCompileOptions* material_options;
    id<MTLDepthStencilState> depths[4] {};
    id<MTLComputePipelineState> video_pipeline;
    id<MTLCommandBuffer> upload;
    id<MTLBlitCommandEncoder> blit;
    size_t upload_bytes {};
    dispatch_semaphore_t upload_slots { dispatch_semaphore_create(3) };
    std::array<Slot, 2> slots;
    unsigned slot_index {};
    std::shared_ptr<Tracker> tracker { std::make_shared<Tracker>() };
    std::map<std::string, Functions> functions;
    std::map<PipelineKey, State> pipelines;
    PipelineArchive archive;
    std::map<unsigned, id<MTLSamplerState>> samplers;
    std::map<std::pair<MTLPixelFormat, NSUInteger>, id<MTLRenderPipelineState>> quad;
    std::map<std::array<NSUInteger, 5>, Scaler> scalers;
    std::string diagnostics;
    size_t frame_number {};
    bool captured {}, dumped {};
    bool protect_copies { true };

    id<MTLBlitCommandEncoder> beginUpload(size_t bytes, Texture* clear = nullptr);
    static bool prepareSample(id<MTLCommandBuffer>, Texture&);
    void finishUpload();
    id<MTLSamplerState> sampler(const ImageDesc&);
    id<MTLFunction> function(Function);
    State pipeline(const PipelineKey&, const Functions&, id<MTLBinaryArchive>);
    id<MTLRenderPipelineState> quadState(id<MTLTexture>);
    bool copy(id<MTLCommandBuffer>, id<MTLTexture> source, id<MTLTexture> target, bool sample = false);
    bool encode(id<MTLCommandBuffer>, const Frame&, Slot&, Resources&, bool capture);
    bool convert(id<MTLCommandBuffer>, const Video&, id<MTLBuffer> __strong&, Resources&);
    bool writeVideo(id<MTLCommandBuffer>, const Frame&, Resources&);
    bool present(id<MTLCommandBuffer>, const Frame&, Resources&, bool capture);
    id<MTLTexture> upscale(id<MTLCommandBuffer>, id<MTLTexture>, id<MTLTexture>);
    bool read(id<MTLCommandBuffer>, id<MTLTexture>, Slot&, Readback, Resources&);
    void captureImage(id<MTLCommandBuffer>, id<MTLTexture>, std::string, std::string, Resources&);
};

}
