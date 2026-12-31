//
//  MetalFrame.mm
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#include "MetalResources.hpp"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>

namespace mirage::metal {
namespace {

size_t FrameBytes(std::span<const Command* const> commands) {
    size_t total = 0;
    for (const auto* command : commands) {
        const auto& cmd = *command;
        if (!cmd.pipeline || !cmd.count || !cmd.instances) continue;
        for (const auto& u : cmd.uniforms) total += Aligned(u.bytes.size());
        for (const auto& v : cmd.vertices) total += Aligned(v.bytes.size());
        total += Aligned(cmd.indices.bytes.size());
    }
    return total;
}

struct Bindings {
    const Pipeline* pipeline {};
    Cull cull {};
    unsigned depth { 4 };
    uint32_t vertex_arena {}, fragment_arena {};
    std::array<const Texture*, 16> vertex_textures {}, fragment_textures {};
};

bool Draw(id<MTLRenderCommandEncoder> encoder, const Command& cmd, id<MTLBuffer> arena,
          uint8_t* contents, size_t& offset, Bindings& bound) {
    auto stage = [&](Bytes bytes) {
        const auto start = offset;
        std::memcpy(contents + offset, bytes.data(), bytes.size());
        offset += Aligned(bytes.size());
        return start;
    };
    if (bound.pipeline != cmd.pipeline.get()) {
        [encoder setRenderPipelineState:cmd.pipeline->state];
        bound.pipeline = cmd.pipeline.get();
    }
    if (bound.cull != cmd.cull) {
        [encoder setCullMode:cmd.cull == Cull::Back ? MTLCullModeBack :
                             cmd.cull == Cull::Front ? MTLCullModeFront : MTLCullModeNone];
        bound.cull = cmd.cull;
    }
    for (const auto& u : cmd.uniforms) {
        if (u.index >= FirstVertexBuffer || u.bytes.empty()) return false;
        const auto start = stage(u.bytes);
        const auto bit = 1u << u.index;
        if (u.vertex) {
            if (bound.vertex_arena & bit) [encoder setVertexBufferOffset:start atIndex:u.index];
            else [encoder setVertexBuffer:arena offset:start atIndex:u.index];
            bound.vertex_arena |= bit;
        }
        if (u.fragment) {
            if (bound.fragment_arena & bit) [encoder setFragmentBufferOffset:start atIndex:u.index];
            else [encoder setFragmentBuffer:arena offset:start atIndex:u.index];
            bound.fragment_arena |= bit;
        }
    }
    for (const auto& s : cmd.samples) {
        if (s.index >= bound.vertex_textures.size()) return false;
        if (s.vertex && bound.vertex_textures[s.index] != s.texture.get()) {
            auto*& previous = bound.vertex_textures[s.index];
            [encoder setVertexTexture:s.texture->value atIndex:s.index];
            if (!previous || previous->sampler != s.texture->sampler)
                [encoder setVertexSamplerState:s.texture->sampler atIndex:s.index];
            previous = s.texture.get();
        }
        if (s.fragment && bound.fragment_textures[s.index] != s.texture.get()) {
            auto*& previous = bound.fragment_textures[s.index];
            [encoder setFragmentTexture:s.texture->value atIndex:s.index];
            if (!previous || previous->sampler != s.texture->sampler)
                [encoder setFragmentSamplerState:s.texture->sampler atIndex:s.index];
            previous = s.texture.get();
        }
    }
    for (size_t i = 0; i < cmd.vertices.size(); ++i) {
        const auto& data = cmd.vertices[i];
        if (!data.storage && data.bytes.empty()) return false;
        const auto start = data.storage ? 0 : stage(data.bytes);
        [encoder setVertexBuffer:(data.storage ? data.storage->value : arena)
                           offset:start atIndex:FirstVertexBuffer + i];
    }
    const auto type = cmd.pipeline->topology;
    if (!cmd.indices.storage && cmd.indices.bytes.empty()) {
        [encoder drawPrimitives:type vertexStart:0 vertexCount:cmd.count instanceCount:cmd.instances];
        return true;
    }
    auto buffer = cmd.indices.storage ? cmd.indices.storage->value : arena;
    const size_t size = cmd.indices.storage ? buffer.length : cmd.indices.bytes.size();
    if (cmd.count > size / sizeof(uint32_t)) return false;
    size_t start = cmd.indices.storage ? 0 : stage(cmd.indices.bytes);
    auto range = [&](uint32_t first, uint32_t count) {
        if (!count) return true;
        if (first > cmd.count || count > cmd.count - first) return false;
        [encoder drawIndexedPrimitives:type indexCount:count indexType:MTLIndexTypeUInt32
                          indexBuffer:buffer indexBufferOffset:start + sizeof(uint32_t) * first
                          instanceCount:cmd.instances];
        return true;
    };
    if (cmd.ranges.empty()) return range(0, cmd.count);
    for (const auto& r : cmd.ranges) if (!range(r.first, r.count)) return false;
    return true;
}

}

bool Device::Impl::prepareSample(id<MTLCommandBuffer> buffer, Texture& image) {
    if (!image.initialized) {
        if (!(image.value.usage & MTLTextureUsageRenderTarget)) return false;
        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        auto color = pass.colorAttachments[0];
        color.texture = image.value;
        color.loadAction = MTLLoadActionClear;
        color.storeAction = MTLStoreActionStore;
        color.clearColor = MTLClearColorMake(0, 0, 0, 0);
        auto clear = [buffer renderCommandEncoderWithDescriptor:pass];
        if (!clear) return false;
        [clear endEncoding];
        image.initialized = true;
        image.mip_dirty = true;
    }
    if (image.mip_dirty && image.mipmapped) {
        auto blit = [buffer blitCommandEncoder];
        if (!blit) return false;
        [blit generateMipmapsForTexture:image.value];
        [blit endEncoding];
        image.mip_dirty = false;
    }
    return true;
}

id<MTLRenderPipelineState> Device::Impl::quadState(id<MTLTexture> dst) {
    auto key = std::make_pair(dst.pixelFormat, dst.sampleCount);
    if (auto it = quad.find(key); it != quad.end()) return it->second;
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [builtin newFunctionWithName:@"fullscreen"];
    desc.fragmentFunction = [builtin newFunctionWithName:@"sample_quad"];
    desc.colorAttachments[0].pixelFormat = dst.pixelFormat;
    desc.rasterSampleCount = dst.sampleCount;
    NSError* error = nil;
    auto value = [device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (!value) tracker->fail(error.localizedDescription.UTF8String ?: "image pipeline unavailable");
    return quad[key] = value;
}

bool Device::Impl::copy(id<MTLCommandBuffer> buffer, id<MTLTexture> src, id<MTLTexture> dst,
                        bool sample) {
    if (!src || !dst || src == dst) return false;
    if (!sample && src.pixelFormat == dst.pixelFormat && src.width == dst.width && src.height == dst.height &&
        src.sampleCount == dst.sampleCount && !dst.framebufferOnly && !src.framebufferOnly &&
        src.usage & MTLTextureUsageRenderTarget) {
        auto encoder = [buffer blitCommandEncoder];
        if (!encoder) return false;
        [encoder copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(src.width, src.height, 1) toTexture:dst
                destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [encoder endEncoding];
        return true;
    }
    auto pipeline = quadState(dst);
    if (!pipeline) return false;
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto target = pass.colorAttachments[0];
    target.texture = dst;
    target.loadAction = MTLLoadActionDontCare;
    target.storeAction = MTLStoreActionStore;
    auto encoder = [buffer renderCommandEncoderWithDescriptor:pass];
    if (!encoder) return false;
    [encoder setRenderPipelineState:pipeline];
    [encoder setFragmentTexture:src atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    return true;
}

bool Device::Impl::encode(id<MTLCommandBuffer> buffer, const Frame& frame, Slot& slot,
                          Resources& resources, bool capture) {
    if (frame.commands.empty() && frame.videos.empty()) return true;
    const auto bytes = FrameBytes(frame.commands);
    const auto capacity = slot.dynamic.length;
    if (bytes > capacity) {
        const auto limit = device.maxBufferLength;
        if (bytes > limit) return false;
        const auto next = std::max<size_t>({ 65536, bytes, capacity + std::min<size_t>(capacity / 2, 1048576) });
        slot.dynamic = [device newBufferWithLength:std::min<size_t>(next, limit) options:upload_options];
        if (!slot.dynamic) return false;
    }
    auto* contents = static_cast<uint8_t*>(slot.dynamic.contents);
    if (slot.video_planes.size() < frame.videos.size()) slot.video_planes.resize(frame.videos.size());
    for (size_t i = 0; i < frame.videos.size(); ++i) {
        const auto& video = frame.videos[i];
        auto& staging = slot.video_planes[i];
        if (!convert(buffer, video, staging, resources)) {
            Video software;
            software.output = video.output;
            if (!video.fallback || !video.fallback(software) ||
                !convert(buffer, software, staging, resources)) return false;
        }
    }

    size_t offset = 0, stage = 0;
    id<MTLRenderCommandEncoder> encoder = nil;
    auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
    auto color = pass.colorAttachments[0];
    Bindings bound;
    const Command* last = nullptr;
    auto end = [&] {
        if (!encoder) return;
        if (last->multisample) {
            if (last->resolve_samples || capture) {
                const auto action = last->store_samples ? MTLStoreActionStoreAndMultisampleResolve :
                                                          MTLStoreActionMultisampleResolve;
                [encoder setColorStoreAction:action atIndex:0];
            }
            last->multisample->initialized = last->store_samples;
            last->output->resolved_only = !last->store_samples;
        }
        if (last->depth) {
            [encoder setDepthStoreAction:last->store_depth ? MTLStoreActionStore : MTLStoreActionDontCare];
            last->depth->initialized = last->store_depth;
        }
        [encoder endEncoding];
        encoder = nil;
    };
    for (const auto* command : frame.commands) {
        const auto& cmd = *command;
        if (cmd.reuse && cmd.output->initialized && !capture) continue;
        if (cmd.copy) {
            end();
            if (!prepareSample(buffer, *cmd.copy) || !copy(buffer, cmd.copy->value, cmd.output->value))
                return false;
            cmd.output->initialized = cmd.output->resolved_only = cmd.output->mip_dirty = true;
            continue;
        }
        bool input = capture && cmd.name.find("godrays_downsample") != std::string::npos;
        if (!cmd.merge || input) end();
        for (const auto& sample : cmd.samples) {
            auto& texture = *sample.texture;
            if (!texture.initialized || (texture.mip_dirty && texture.mipmapped)) {
                end();
                if (!prepareSample(buffer, texture)) return false;
            }
            if (texture.value == cmd.output->value) {
                end();
                return false;
            }
            if (input && sample.index == 0)
                captureImage(buffer, texture.value, diagnostics + "/stage-" + std::to_string(stage++),
                             "input/" + cmd.name, resources);
        }
        if (!encoder) {
            bool clear = cmd.clear || !cmd.output->initialized;
            if (cmd.multisample && !clear && (cmd.output->resolved_only || !cmd.multisample->initialized)) {
                if (!copy(buffer, cmd.output->value, cmd.multisample->value)) return false;
            }
            color.texture = cmd.multisample ? cmd.multisample->value : cmd.output->value;
            color.loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
            if (clear) {
                const bool unorm = color.texture.pixelFormat == MTLPixelFormatRGBA8Unorm;
                auto channel = [&](float value) -> double {
                    if (!std::isfinite(value)) return 0.0;
                    return unorm ? std::round(std::clamp(value, 0.f, 1.f) * 255.f) / 255.0 : value;
                };
                color.clearColor = MTLClearColorMake(channel(cmd.color[0]), channel(cmd.color[1]),
                                                     channel(cmd.color[2]), channel(cmd.color[3]));
            }
            if (cmd.multisample && (cmd.resolve_samples || capture)) {
                color.resolveTexture = cmd.output->value;
                color.storeAction = MTLStoreActionUnknown;
            } else {
                color.resolveTexture = nil;
                color.storeAction = MTLStoreActionStore;
            }
            if (cmd.depth) {
                pass.depthAttachment.texture = cmd.depth->value;
                pass.depthAttachment.loadAction = cmd.clear_depth || !cmd.depth->initialized ?
                    MTLLoadActionClear : MTLLoadActionLoad;
                pass.depthAttachment.storeAction = MTLStoreActionUnknown;
                pass.depthAttachment.clearDepth = 1.0;
                cmd.depth->initialized = true;
            } else if (last && last->depth) {
                pass.depthAttachment.texture = nil;
                pass.depthAttachment.storeAction = MTLStoreActionDontCare;
            }
            encoder = [buffer renderCommandEncoderWithDescriptor:pass];
            if (!encoder) return false;
            bound = {};
            [encoder setFrontFacingWinding:MTLWindingCounterClockwise];
            cmd.output->initialized = cmd.output->mip_dirty = true;
            cmd.output->resolved_only = !cmd.multisample;
        }
        last = &cmd;
        if (cmd.pipeline && cmd.count && cmd.instances) {
            const auto depth = (cmd.depth_test ? 1u : 0u) | (cmd.depth_write ? 2u : 0u);
            if (bound.depth != depth) {
                [encoder setDepthStencilState:depths[depth]];
                bound.depth = depth;
            }
            if (!Draw(encoder, cmd, slot.dynamic, contents, offset, bound)) {
                end();
                return false;
            }
        }
        if (capture && (cmd.name.find("color_grading") != std::string::npos ||
                        cmd.name.find("godrays_combine") != std::string::npos ||
                        cmd.name.find("combine_hdr") != std::string::npos)) {
            end();
            captureImage(buffer, cmd.output->value, diagnostics + "/stage-" + std::to_string(stage++),
                         "output/" + cmd.name, resources);
        }
    }
    end();
    return true;
}

bool Device::submit(const Frame& frame) {
    @autoreleasepool {
        auto& d = *impl;
        const bool media_only = !frame.result && !frame.videos.empty() && frame.commands.empty() &&
                                frame.outputs.empty() && !frame.pixel_buffer && !frame.readback;
        if (failed() || (!frame.result && !media_only)) return false;
        d.finishUpload();
        auto tracker = d.tracker;
        auto& slot = d.slots[d.slot_index++ % d.slots.size()];
        auto gate = slot.gate;
        if (dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC))) {
            tracker->fail("no Metal frame slot became available");
            return false;
        }
        auto buffer = [d.queue commandBuffer];
        auto resources = slot.resources;
        if (!media_only) ++d.frame_number;
        std::error_code ec;
        const bool capture = !media_only && !d.diagnostics.empty() && !d.captured &&
            std::filesystem::exists(d.diagnostics + "/capture", ec);
        if (!buffer || !d.encode(buffer, frame, slot, *resources, capture) ||
            (frame.pixel_buffer && !d.writeVideo(buffer, frame, *resources)) ||
            (frame.readback && !d.read(buffer, frame.result->value, slot, frame.readback, *resources)) ||
            !d.present(buffer, frame, *resources, capture)) {
            resources->reset();
            dispatch_semaphore_signal(gate);
            tracker->fail("unable to encode Metal frame");
            return false;
        }
        if (!media_only && !d.diagnostics.empty()) {
            if (d.frame_number == 606) resources->completed.emplace_back([path = d.diagnostics] {
                std::ofstream(path + "/ready") << "live-frame-ready";
            });
            if (capture) {
                d.captured = true;
                d.captureImage(buffer, frame.result->value, d.diagnostics + "/frame.ppm", "", *resources);
                resources->completed.emplace_back([path = d.diagnostics] {
                    std::ofstream(path + "/captured") << "capture-complete";
                });
            }
        } else if (!media_only && !d.dumped) {
            if (auto* file = std::getenv("SCENERENDERER_DUMP_FRAME"); file && *file) {
                auto* at = std::getenv("SCENERENDERER_DUMP_FRAME_AT");
                if (!at || d.frame_number >= std::strtoul(at, nullptr, 10)) {
                    d.dumped = true;
                    d.captureImage(buffer, frame.result->value, file, "", *resources);
                }
            } else d.dumped = true;
        }
        auto completed = frame.completed;
        dispatch_group_enter(tracker->pending);
        [buffer addCompletedHandler:^(id<MTLCommandBuffer> cmd) {
            @autoreleasepool {
                tracker->complete(cmd);
                if (cmd.status == MTLCommandBufferStatusCompleted) {
                    for (auto& notify : resources->prepared) notify();
                    for (auto& notify : resources->completed) notify();
                }
                resources->reset();
                if (completed) completed(!tracker->failed.load());
            }
            dispatch_semaphore_signal(gate);
            dispatch_group_leave(tracker->pending);
        }];
        [buffer commit];
        if (d.archive.descriptors) d.archive.publish(d.device);
        return true;
    }
}

}
