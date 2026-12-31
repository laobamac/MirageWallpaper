//
//  MetalDevice.mm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "MetalResources.hpp"
#include "MetalShaders.hpp"
#include <algorithm>
#include <bit>
#include <cstdio>
#include <cstring>

// https://github.com/iOrange/bcdec v0.985 SHA-256 134520764d96f70a27db814173616c89ad85db95fbd3328417c7a8c77e7ca189
#define BCDEC_STATIC
#define BCDEC_IMPLEMENTATION
#include <bcdec.h>

namespace mirage::metal {
namespace {

constexpr size_t UploadLimit = 32 * 1024 * 1024;

MTLPixelFormat PixelFormat(Format format) {
    switch (format) {
    case Format::BC1: return MTLPixelFormatBC1_RGBA;
    case Format::BC2: return MTLPixelFormatBC2_RGBA;
    case Format::BC3: return MTLPixelFormatBC3_RGBA;
    case Format::BC7: return MTLPixelFormatBC7_RGBAUnorm;
    case Format::R: return MTLPixelFormatR8Unorm;
    case Format::RG: return MTLPixelFormatRG8Unorm;
    case Format::RGB:
    case Format::RGBA: return MTLPixelFormatRGBA8Unorm;
    case Format::HDR: return MTLPixelFormatRGBA16Float;
    case Format::Depth: return MTLPixelFormatDepth32Float;
    }
}

unsigned UnitSize(Format format) {
    switch (format) {
    case Format::R: return 1;
    case Format::RG: return 2;
    case Format::RGB: return 3;
    case Format::RGBA:
    case Format::Depth: return 4;
    case Format::BC1:
    case Format::HDR: return 8;
    default: return 16;
    }
}

void ExpandBlocks(uint8_t* dst, size_t stride, const Level& level, Format format) {
    const uint8_t* src = level.bytes.data();
    for (unsigned y = 0; y < level.height; y += 4) {
        for (unsigned x = 0; x < level.width; x += 4) {
            alignas(16) uint8_t block[64];
            switch (format) {
            case Format::BC1: bcdec_bc1(src, block, 16); break;
            case Format::BC2: bcdec_bc2(src, block, 16); break;
            case Format::BC3: bcdec_bc3(src, block, 16); break;
            case Format::BC7: bcdec_bc7(src, block, 16); break;
            default: return;
            }
            src += UnitSize(format);
            for (unsigned r = 0; r < std::min(4u, level.height - y); ++r)
                std::memcpy(dst + (y + r) * stride + x * 4, block + r * 16,
                            std::min(4u, level.width - x) * 4);
        }
    }
}

NSString* String(std::string_view value) {
    return [[NSString alloc] initWithBytes:value.data() length:value.size()
                                 encoding:NSUTF8StringEncoding];
}

MTLCompileOptions* CompileOptions(bool fast) {
    auto options = [MTLCompileOptions new];
    options.languageVersion = MTLLanguageVersion3_1;
    if (@available(macOS 15.0, *)) {
        options.mathMode = fast ? MTLMathModeFast : MTLMathModeSafe;
        options.mathFloatingPointFunctions = fast ? MTLMathFloatingPointFunctionsFast :
                                                    MTLMathFloatingPointFunctionsPrecise;
    } else {
        options.fastMathEnabled = fast;
    }
    return options;
}

MTLVertexFormat VertexFormat(const Attribute& attr) {
    if (attr.count < 1 || attr.count > 4) return MTLVertexFormatInvalid;
    MTLVertexFormat base = attr.component == Component::Unsigned ? MTLVertexFormatUInt :
                           attr.component == Component::Signed ? MTLVertexFormatInt :
                           MTLVertexFormatFloat;
    return static_cast<MTLVertexFormat>(base + attr.count - 1);
}

}

void Tracker::fail(std::string message) {
    if (failed.exchange(true)) return;
    std::fprintf(stderr, "SceneRenderer Metal: %s\n", message.c_str());
    if (failure) failure(std::move(message));
}

void Tracker::complete(id<MTLCommandBuffer> buffer) {
    if (buffer.status != MTLCommandBufferStatusCompleted)
        fail(buffer.error.localizedDescription.UTF8String ?: "command buffer failed");
}

Tracker::~Tracker() {
    if (cv_cache) CFRelease(cv_cache);
}

Device::Device(): impl(std::make_unique<Impl>()) {}
Device::~Device() { wait(); }

bool Device::start(std::string cache, std::function<void(std::string)> failure, void* queue) {
    @autoreleasepool {
        auto& d = *impl;
        d.tracker->failure = std::move(failure);
        d.imported_queue = queue != nullptr;
        d.queue = (__bridge id<MTLCommandQueue>)queue;
        d.device = d.queue ? d.queue.device : MTLCreateSystemDefaultDevice();
        if (d.device.hasUnifiedMemory) d.upload_options |= MTLResourceCPUCacheModeWriteCombined;
        if (!d.queue) d.queue = [d.device newCommandQueue];
        if (!d.queue) {
            d.tracker->fail("no Metal command queue");
            return false;
        }
        if (const auto* path = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR")) d.diagnostics = path;
        d.precise_options = CompileOptions(false);
        d.material_options = d.diagnostics.empty() || !std::getenv("SCENERENDERER_PRECISE_MATH") ?
                             CompileOptions(true) : d.precise_options;
        d.protect_copies = d.diagnostics.empty() || !std::getenv("SCENERENDERER_OPTIMIZE_COPIES");
        NSError* error = nil;
        d.builtin = [d.device newLibraryWithSource:String(ShaderSource) options:d.precise_options error:&error];
        if (!d.builtin) {
            d.tracker->fail(error.localizedDescription.UTF8String ?: "built-in shaders unavailable");
            return false;
        }
        for (unsigned i = 0; i < 4; ++i) {
            auto desc = [MTLDepthStencilDescriptor new];
            desc.depthCompareFunction = i & 1 ? MTLCompareFunctionLessEqual : MTLCompareFunctionAlways;
            desc.depthWriteEnabled = (i & 3) == 3;
            d.depths[i] = [d.device newDepthStencilStateWithDescriptor:desc];
            if (!d.depths[i]) {
                d.tracker->fail("depth state unavailable");
                return false;
            }
        }
        CVMetalTextureCacheCreate(nullptr, nullptr, d.device, nullptr, &d.tracker->cv_cache);
        if (const auto* enabled = std::getenv("SCENERENDERER_BINARY_ARCHIVE");
            enabled && std::string_view(enabled) == "1" && d.diagnostics.empty())
            d.archive.root = std::move(cache);
        return true;
    }
}

uint64_t Device::defaultRegistryID() {
    @autoreleasepool { return MTLCreateSystemDefaultDevice().registryID; }
}

Image Device::importTexture(void* texture, bool& tracked) {
    auto value = (__bridge id<MTLTexture>)texture;
    if (!value || value.device.registryID != impl->device.registryID) return {};
    auto image = std::make_shared<Texture>();
    tracked = value.hazardTrackingMode != MTLHazardTrackingModeUntracked;
    image->value = value;
    image->initialized = true;
    return image;
}

uint32_t Device::sampleCount(uint32_t requested) const {
    for (auto count : { 8u, 4u, 2u }) {
        if (count <= requested && [impl->device supportsTextureSampleCount:count]) return count;
    }
    return 1;
}

id<MTLSamplerState> Device::Impl::sampler(const ImageDesc& image) {
    unsigned key = image.repeat_x | image.repeat_y << 1 | image.linear_mag << 2 |
                   image.linear_min << 3;
    if (auto it = samplers.find(key); it != samplers.end()) return it->second;
    auto desc = [MTLSamplerDescriptor new];
    desc.sAddressMode = image.repeat_x ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
    desc.tAddressMode = image.repeat_y ? MTLSamplerAddressModeRepeat : MTLSamplerAddressModeClampToEdge;
    desc.magFilter = image.linear_mag ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    desc.minFilter = image.linear_min ? MTLSamplerMinMagFilterLinear : MTLSamplerMinMagFilterNearest;
    desc.mipFilter = MTLSamplerMipFilterLinear;
    return samplers[key] = [device newSamplerStateWithDescriptor:desc];
}

id<MTLBlitCommandEncoder> Device::Impl::beginUpload(size_t bytes, Texture* clear) {
    if (upload && upload_bytes + bytes > UploadLimit) finishUpload();
    if (!upload) {
        if (dispatch_semaphore_wait(upload_slots, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)))
            return nil;
        upload = [queue commandBuffer];
        if (!upload) {
            dispatch_semaphore_signal(upload_slots);
            return nil;
        }
    }
    if (clear) {
        [blit endEncoding];
        blit = nil;
        if (!prepareSample(upload, *clear)) return nil;
    }
    if (!blit) blit = [upload blitCommandEncoder];
    if (!blit) return nil;
    upload_bytes += bytes;
    return blit;
}

void Device::Impl::finishUpload() {
    if (!upload) return;
    [blit endEncoding];
    auto state = tracker;
    auto slots = upload_slots;
    dispatch_group_enter(state->pending);
    [upload addCompletedHandler:^(id<MTLCommandBuffer> cmd) {
        state->complete(cmd);
        dispatch_semaphore_signal(slots);
        dispatch_group_leave(state->pending);
    }];
    [upload commit];
    upload = nil;
    blit = nil;
    upload_bytes = 0;
}

void Device::finishUpload() {
    @autoreleasepool { impl->finishUpload(); }
}

Image Device::texture(const ImageDesc& info, std::span<const Level> levels) {
    @autoreleasepool {
        if (!info.width || !info.height || info.width > 16384 || info.height > 16384 ||
            !info.levels || info.levels > unsigned(std::bit_width(std::max(info.width, info.height))) ||
            (info.samples > 1 && (info.levels != 1 || !levels.empty())) ||
            (!levels.empty() && levels.size() != info.levels)) return {};
        const bool bc = info.format <= Format::BC7;
        const bool expand = bc && !impl->device.supportsBCTextureCompression;
        const auto format = expand ? MTLPixelFormatRGBA8Unorm : PixelFormat(info.format);
        auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                             width:info.width height:info.height mipmapped:info.levels > 1];
        desc.storageMode = MTLStorageModePrivate;
        desc.mipmapLevelCount = info.levels;
        desc.usage = info.render_target ? MTLTextureUsageRenderTarget : MTLTextureUsageShaderRead;
        if (info.samples > 1) {
            desc.textureType = MTLTextureType2DMultisample;
            desc.sampleCount = info.samples;
        } else if (info.format != Format::Depth) {
            desc.usage |= MTLTextureUsageShaderRead;
        }
        if (info.video) desc.usage |= MTLTextureUsageShaderWrite;
        if (info.copy_source && impl->protect_copies) desc.allowGPUOptimizedContents = NO;
        auto image = std::make_shared<Texture>();
        image->mipmapped = info.levels > 1;
        image->value = [impl->device newTextureWithDescriptor:desc];
        if (!image->value) return {};
        if (desc.usage & MTLTextureUsageShaderRead) {
            image->sampler = impl->sampler(info);
            if (!image->sampler) return {};
        }
        if (levels.empty()) return image;

        struct Region {
            unsigned mip, y;
            Level part;
            size_t pitch, stride, rows, offset;
        };
        std::array<Region, 16> regions {};
        size_t total = 0, count = 0;
        auto flush = [&] {
            @autoreleasepool {
                if (!total) return false;
                auto encoder = impl->beginUpload(total);
                if (!encoder) return false;
                auto staging = [impl->device newBufferWithLength:total options:impl->upload_options];
                if (!staging) return false;
                auto* contents = static_cast<uint8_t*>(staging.contents);
                for (size_t i = 0; i < count; ++i) {
                    const auto& r = regions[i];
                    auto* dst = contents + r.offset;
                    if (expand) {
                        ExpandBlocks(dst, r.stride, r.part, info.format);
                    } else if (info.format != Format::RGB && r.pitch == r.stride) {
                        std::memcpy(dst, r.part.bytes.data(), r.part.bytes.size());
                    } else {
                        for (size_t row = 0; row < r.rows; ++row) {
                            auto* src = r.part.bytes.data() + row * r.pitch;
                            if (info.format == Format::RGB) {
                                for (unsigned x = 0; x < r.part.width; ++x) {
                                    std::memcpy(dst + x * 4, src + x * 3, 3);
                                    dst[x * 4 + 3] = 255;
                                }
                            } else std::memcpy(dst, src, r.pitch);
                            dst += r.stride;
                        }
                    }
                    [encoder copyFromBuffer:staging sourceOffset:r.offset sourceBytesPerRow:r.stride
                        sourceBytesPerImage:r.rows * r.stride sourceSize:MTLSizeMake(r.part.width, r.part.height, 1)
                        toTexture:image->value destinationSlice:0 destinationLevel:r.mip
                        destinationOrigin:MTLOriginMake(0, r.y, 0)];
                }
                total = count = 0;
                return true;
            }
        };
        const size_t limit = std::min<size_t>(UploadLimit, impl->device.maxBufferLength);
        const unsigned block = bc ? 4 : 1;
        for (unsigned i = 0; i < levels.size(); ++i) {
            const auto& level = levels[i];
            if (level.width != std::max(1u, info.width >> i) ||
                level.height != std::max(1u, info.height >> i)) return {};
            size_t pitch = ((level.width + block - 1) / block) * UnitSize(info.format);
            size_t rows = (level.height + block - 1) / block;
            if (level.bytes.size() < rows * pitch) return {};
            size_t stride = Aligned(expand || info.format == Format::RGB ? level.width * 4 : pitch);
            size_t batch = limit / (stride * (expand ? 4 : 1));
            if (!batch) return {};
            for (size_t row = 0; row < rows; row += batch) {
                const size_t n = std::min(batch, rows - row);
                const auto y = static_cast<unsigned>(row * block);
                const auto h = std::min(level.height - y, static_cast<unsigned>(n * block));
                const size_t storage_rows = expand ? h : n;
                if ((count == regions.size() || total + storage_rows * stride > limit) && !flush())
                    return {};
                Level part { level.width, h, level.bytes.subspan(row * pitch, n * pitch) };
                regions[count++] = { i, y, part, pitch, stride, storage_rows, total };
                total += storage_rows * stride;
            }
        }
        if (!flush()) return {};
        image->initialized = true;
        return image;
    }
}

bool Device::updateAtlas(const Image& image, Bytes data, unsigned stride, unsigned x, unsigned y,
                         unsigned width, unsigned height) {
    @autoreleasepool {
        if (!image || !width || !height || x + size_t(width) > std::min<size_t>(stride, image->value.width) ||
            y + size_t(height) > image->value.height || (y + size_t(height)) * stride > data.size())
            return false;
        size_t pitch = Aligned(width);
        auto staging = [impl->device newBufferWithLength:pitch * height options:MTLResourceStorageModeShared];
        if (!staging) return false;
        auto* dst = static_cast<uint8_t*>(staging.contents);
        auto* src = data.data() + size_t(y) * stride + x;
        if (pitch == width && width == stride) {
            std::memcpy(dst, src, pitch * height);
        } else {
            for (unsigned i = 0; i < height; ++i)
                std::memcpy(dst + pitch * i, src + size_t(i) * stride, width);
        }
        auto encoder = impl->beginUpload(pitch * height, image->initialized ? nullptr : image.get());
        if (!encoder) return false;
        [encoder copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:pitch
            sourceBytesPerImage:pitch * height sourceSize:MTLSizeMake(width, height, 1)
            toTexture:image->value destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(x, y, 0)];
        return true;
    }
}

Storage Device::buffer(Bytes bytes) {
    @autoreleasepool {
        if (bytes.empty() || bytes.size() > impl->device.maxBufferLength) return {};
        auto staging = [impl->device newBufferWithBytes:bytes.data() length:bytes.size()
                                               options:MTLResourceStorageModeShared];
        if (!staging) return {};
        auto result = std::make_shared<Buffer>();
        if (impl->device.hasUnifiedMemory || bytes.size() < 4096) {
            result->value = staging;
        } else {
            result->value = [impl->device newBufferWithLength:bytes.size() options:MTLResourceStorageModePrivate];
            if (!result->value) return {};
            auto encoder = impl->beginUpload(bytes.size());
            if (!encoder) return {};
            [encoder copyFromBuffer:staging sourceOffset:0 toBuffer:result->value destinationOffset:0 size:bytes.size()];
        }
        return result;
    }
}

id<MTLFunction> Device::Impl::function(Function func) {
    auto lib = builtin;
    if (!func.source.empty()) {
        NSError* error = nil;
        auto options = func.fast_math ? material_options : precise_options;
        lib = [device newLibraryWithSource:String(func.source) options:options error:&error];
        if (!lib) {
            std::fprintf(stderr, "Metal shader %s failed (%ld)\n", String(func.entry).UTF8String,
                         static_cast<long>(error.code));
            return nil;
        }
    }
    return [lib newFunctionWithName:String(func.entry)];
}

State Device::Impl::pipeline(const PipelineKey& key, const Functions& functions,
                             id<MTLBinaryArchive> binary) {
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = functions.vertex;
    desc.fragmentFunction = functions.fragment;
    desc.rasterSampleCount = key.samples;
    desc.inputPrimitiveTopology = key.topology == Topology::Points ?
        MTLPrimitiveTopologyClassPoint : MTLPrimitiveTopologyClassTriangle;
    if (key.depth) desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    if (key.streams.size() + FirstVertexBuffer > 31) return {};
    auto layout = [MTLVertexDescriptor new];
    for (size_t i = 0; i < key.streams.size(); ++i) {
        const auto& s = key.streams[i];
        if (!s.stride || s.stride > 2048) return {};
        auto stream = layout.layouts[FirstVertexBuffer + i];
        stream.stride = s.stride;
        stream.stepFunction = s.constant ? MTLVertexStepFunctionConstant :
            s.instanced ? MTLVertexStepFunctionPerInstance : MTLVertexStepFunctionPerVertex;
        if (s.constant) stream.stepRate = 0;
    }
    for (const auto& attr : key.attributes) {
        if (attr.location >= 31 || attr.stream >= key.streams.size() ||
            attr.offset + attr.count * 4 > key.streams[attr.stream].stride) return {};
        auto input = layout.attributes[attr.location];
        if (input.format != MTLVertexFormatInvalid || VertexFormat(attr) == MTLVertexFormatInvalid) return {};
        input.format = VertexFormat(attr);
        input.offset = attr.offset;
        input.bufferIndex = FirstVertexBuffer + attr.stream;
    }
    desc.vertexDescriptor = layout;
    auto color = desc.colorAttachments[0];
    color.pixelFormat = key.hdr ? MTLPixelFormatRGBA16Float : MTLPixelFormatRGBA8Unorm;
    color.writeMask = key.write_alpha ? MTLColorWriteMaskAll :
        MTLColorWriteMaskRed | MTLColorWriteMaskGreen | MTLColorWriteMaskBlue;
    color.blendingEnabled = key.blend == Blend::Translucent || key.blend == Blend::Additive;
    if (color.blendingEnabled) {
        color.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        color.sourceAlphaBlendFactor = key.source_alpha_one ? MTLBlendFactorOne : MTLBlendFactorSourceAlpha;
        color.destinationRGBBlendFactor = color.destinationAlphaBlendFactor =
            key.blend == Blend::Additive ? MTLBlendFactorOne : MTLBlendFactorOneMinusSourceAlpha;
    }
    desc.alphaToCoverageEnabled = key.blend == Blend::Coverage && key.samples > 1;
    auto pipeline = std::make_shared<Pipeline>();
    NSError* error = nil;
    if (binary) desc.binaryArchives = @[binary];
    pipeline->state = [device newRenderPipelineStateWithDescriptor:desc
        options:binary ? MTLPipelineOptionFailOnBinaryArchiveMiss : MTLPipelineOptionNone
        reflection:nullptr error:&error];
    if (!pipeline->state && binary) {
        desc.binaryArchives = @[];
        pipeline->state = [device newRenderPipelineStateWithDescriptor:desc error:&error];
    }
    if (!binary && archive.url && !archive.descriptors) pipeline->descriptor = desc;
    if (!pipeline->state) {
        std::fprintf(stderr, "Metal pipeline %s: %s\n", key.program.c_str(),
                     error.localizedDescription.UTF8String ?: "creation failed");
        return {};
    }
    pipeline->topology = key.topology == Topology::Points ? MTLPrimitiveTypePoint :
                         key.topology == Topology::Triangles ? MTLPrimitiveTypeTriangle :
                         MTLPrimitiveTypeTriangleStrip;

    return pipeline;
}

bool Device::preparePipelines(std::span<const PipelineRequest> requests) {
    struct Task {
        Functions functions;
        Function vertex, fragment;
        std::vector<std::pair<const PipelineKey*, State>> states;
    };
    auto& d = *impl;
    std::map<std::string, Task> programs;
    std::map<PipelineKey, State> missing;
    for (const auto& job : requests) {
        auto current = d.pipelines.find(job.key);
        const bool cached = current != d.pipelines.end();
        if (job.cache_hit) *job.cache_hit = cached;
        if (cached) {
            if (job.destination) *job.destination = current->second;
            continue;
        }
        auto [it, added] = missing.try_emplace(job.key);
        if (!added) continue;
        auto& task = programs[job.key.program];
        if (task.states.empty()) {
            task.vertex = job.vertex;
            task.fragment = job.fragment;
            if (auto f = d.functions.find(job.key.program); f != d.functions.end())
                task.functions = f->second;
        }
        task.states.emplace_back(&it->first, nullptr);
    }
    if (missing.empty()) return true;
    auto binary = d.archive.open(d.device, missing);
    std::vector<Task*> tasks;
    for (auto& [name, task] : programs) tasks.push_back(&task);
    const auto workers = std::min<size_t>(4, tasks.size());
    auto prepare = [&](size_t worker) {
        for (size_t i = worker; i < tasks.size(); i += workers) {
            @autoreleasepool {
                auto& task = *tasks[i];
                if (!task.functions.vertex)
                    task.functions = { d.function(task.vertex), d.function(task.fragment) };
                if (!task.functions.vertex || !task.functions.fragment) continue;
                for (auto& [key, state] : task.states) state = d.pipeline(*key, task.functions, binary);
            }
        }
    };
    if (workers == 1) prepare(0);
    else dispatch_apply(workers, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                        ^(size_t worker) { prepare(worker); });

    for (auto& [name, task] : programs) {
        for (auto& [key, state] : task.states) {
            if (!state) return false;
            missing.at(*key) = std::move(state);
        }
        if (d.functions.size() >= 256) d.functions.erase(d.functions.begin());
        d.functions.emplace(name, task.functions);
    }
    for (const auto& job : requests) {
        if (job.destination && missing.contains(job.key)) *job.destination = missing.at(job.key);
    }
    if (!binary) d.archive.stage(missing);
    d.pipelines.merge(missing);
    while (d.pipelines.size() > 512) d.pipelines.erase(d.pipelines.begin());
    return true;
}

bool Device::failed() const { return impl->tracker->failed.load(); }

void Device::wait() {
    finishUpload();
    auto& tracker = impl->tracker;
    if (dispatch_group_wait(tracker->pending, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)))
        tracker->fail("timeout waiting for Metal");
}

}
