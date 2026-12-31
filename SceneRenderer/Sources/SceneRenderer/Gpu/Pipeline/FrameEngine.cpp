//
//  FrameEngine.cpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

module;

#include "MetalDevice.hpp"
#include "FrameGraph/Pass.hpp"
#include <rstd/macro.hpp>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <stdexcept>
#include <unordered_map>
#include <unordered_set>

module sr.render;

import sr.core;
import sr.types;
import sr.scene;
import sr.text;
import sr.spec_texs;
import sr.rgraph;
import sr.shader_compile;
import sr.video_source;
import wavsen.video;
import rstd.cppstd;
import rstd.log;

namespace sr::render {
namespace {
namespace gpu = mirage::metal;

gpu::Format FormatOf(TextureFormat format) {
    switch (format) {
    case TextureFormat::BC1: return gpu::Format::BC1;
    case TextureFormat::BC2: return gpu::Format::BC2;
    case TextureFormat::BC3: return gpu::Format::BC3;
    case TextureFormat::BC7: return gpu::Format::BC7;
    case TextureFormat::R8: return gpu::Format::R;
    case TextureFormat::RG8: return gpu::Format::RG;
    case TextureFormat::RGB8: return gpu::Format::RGB;
    case TextureFormat::RGBA8: return gpu::Format::RGBA;
    case TextureFormat::RGBA16F: return gpu::Format::HDR;
    case TextureFormat::D32F: return gpu::Format::Depth;
    }
}

void SetSampler(gpu::ImageDesc& image, const TextureSample& sample) {
    image.repeat_x = sample.wrapS == TextureWrap::REPEAT;
    image.repeat_y = sample.wrapT == TextureWrap::REPEAT;
    image.linear_mag = sample.magFilter == TextureFilter::LINEAR;
    image.linear_min = sample.minFilter == TextureFilter::LINEAR;
}

gpu::ImageDesc TargetDesc(const TextureKey& key) {
    gpu::ImageDesc result {
        .width = static_cast<uint32_t>(key.width),
        .height = static_cast<uint32_t>(key.height),
        .levels = key.mipmap_level,
        .samples = key.samples,
        .format = FormatOf(key.format),
        .render_target = true,
        .copy_source = (key.image_usage & CopySource) != 0
    };
    SetSampler(result, key.sample);
    return result;
}

void ResolveSizes(Scene& scene, uint32_t width, uint32_t height, unsigned samples) {
    std::unordered_set<std::string> visiting, ready;
    auto resolve = [&](auto&& self, const std::string& name, SceneRenderTarget& rt) -> void {
        if (ready.contains(name)) return;
        if (!visiting.insert(name).second) throw std::runtime_error("cyclic target size: " + name);
        auto scaled = [&](double value, bool rounded) {
            const double size = rt.bind.scale * value;
            if (!std::isfinite(size)) throw std::runtime_error("invalid target size: " + name);
            return static_cast<int32_t>(std::clamp(rounded ? std::round(size) : size, 1.0, 2147483647.0));
        };
        if (rt.bind.enable && rt.bind.screen) {
            rt.width = scaled(width, false);
            rt.height = scaled(height, false);
            auto camera = scene.cameras.find(rt.bind.name);
            if (!rt.bind.name.empty() && camera != scene.cameras.end() && camera->second) {
                auto attached = camera->second->GetAttachedNode();
                if (attached.is_some() && (*attached)->Parent()) {
                    const auto size = ProjectedLayerPhysicalExtent(scene, *(*attached)->Parent(), width, height);
                    rt.width = scaled(size[0], true);
                    rt.height = scaled(size[1], true);
                }
            }
        } else if (rt.bind.enable) {
            auto source = scene.renderTargets.find(rt.bind.name);
            if (source != scene.renderTargets.end()) {
                self(self, source->first, source->second);
                rt.width = scaled(source->second.width, false);
                rt.height = scaled(source->second.height, false);
            }
        }
        rt.physical_width = std::clamp(rt.width, 1, 16384);
        rt.physical_height = std::clamp(rt.height, 1, 16384);
        if (rt.has_mipmap) {
            auto size = std::min(rt.physical_width, rt.physical_height);
            rt.mipmap_level = std::max(3u, static_cast<unsigned>(std::log2(size))) - 2u;
        }
        if (name == SpecTex_Default) rt.sample_count = samples;
        rt.transfer_source = std::getenv("SCENERENDERER_DIAGNOSTICS_DIR") != nullptr;
        rt.transfer_destination = false;
        visiting.erase(name);
        ready.insert(name);
    };
    for (auto& [name, target] : scene.renderTargets) resolve(resolve, name, target);
    scene.shaderValueUpdater->SetScreenSize(width, height);
}

struct Asset {
    std::vector<gpu::Image> slots;
    std::unique_ptr<media::VideoSource> video;
    bool atlas {};
};

struct Target {
    gpu::ImageDesc desc;
    gpu::Image image;
};

struct StreamRecord {
    const void* address {};
    uint64_t generation {};
    size_t size {};
    size_t hash {};
    auto operator<=>(const StreamRecord&) const = default;
};

struct SavedDraw {
    std::vector<gpu::Uniform> uniforms;
    std::array<float, 4> color {};
    uint32_t count {}, instances {};
    bool valid {};

    bool unchanged(const gpu::Command& cmd) {
        if (valid && count == cmd.count && instances == cmd.instances &&
            std::memcmp(color.data(), cmd.color.data(), sizeof(float) * color.size()) == 0 &&
            uniforms == cmd.uniforms) return true;
        count = cmd.count;
        instances = cmd.instances;
        color = cmd.color;
        uniforms = cmd.uniforms;
        valid = true;
        return false;
    }
};

struct DrawState {
    CustomShaderPass::Desc* desc {};
    SceneMesh* mesh {};
    SceneMaterial* material {};
    std::shared_ptr<const shader::Program> program;
    std::vector<std::shared_ptr<Asset>> sources;
    std::optional<SavedDraw> saved;
    bool transparent {}, constant_input {}, clamp_coverage {};
};

struct Item {
    RenderPass* pass {};
    rg::NodeID id {};
    std::string name;
    std::optional<rg::PassNode::Type> type;
    std::vector<std::string> releases;
    bool cache_hit {};
};

void SetUniform(const DrawState& state, gpu::Command& command, std::string_view name,
                std::span<const float> value) {
    const auto& blocks = state.program->layout.blocks;
    for (size_t i = 0; i < blocks.size(); ++i) {
        auto it = blocks[i].member_map.find(name);
        if (it == blocks[i].member_map.end()) continue;
        const auto& field = it->second;
        auto& bytes = command.uniforms[i].bytes;
        if (field.offset > bytes.size() || field.size > bytes.size() - field.offset) continue;
        auto* dst = bytes.data() + field.offset;
        const auto size = value.size_bytes();
        auto put = [&](uint8_t* ptr, const float* data, size_t length) {
            if (field.scalar == shader::Scalar::Float) {
                std::memcpy(ptr, data, length);
                return;
            }
            for (size_t n = 0; n + 4 <= length; n += 4) {
                double v = data[n / 4];
                if (!std::isfinite(v)) v = 0;
                uint32_t bits = field.scalar == shader::Scalar::Boolean ? uint32_t(v != 0) :
                    field.scalar == shader::Scalar::Signed ?
                    static_cast<uint32_t>(static_cast<int32_t>(std::clamp(v, -2147483648.0, 2147483647.0))) :
                    static_cast<uint32_t>(std::clamp(v, 0.0, 4294967295.0));
                std::memcpy(ptr + n, &bits, sizeof(bits));
            }
        };
        if (size != field.size) std::memset(dst, 0, field.size);
        if (!size) continue;
        if (field.slot_count > 1 && field.slot_payload && field.slot_payload < field.slot_stride &&
            field.slot_count * field.slot_stride <= field.size && size == field.slot_count * field.slot_payload) {
            for (size_t j = 0; j < field.slot_count; ++j)
                put(dst + j * field.slot_stride, value.data() + j * field.slot_payload / 4, field.slot_payload);
        } else put(dst, value.data(), std::min(field.size, size));
    }
}

void SetUniform(const DrawState& state, gpu::Command& command, std::string_view name,
                const ShaderValue& value) {
    SetUniform(state, command, name, std::span(value.data(), value.size()));
}

void InitUniforms(Scene& scene, DrawState& state, gpu::Command& command) {
    const auto& layout = state.program->layout;
    for (const auto& block : layout.blocks) {
        gpu::Uniform u { .index = block.index };
        for (const auto& b : layout.bindings) {
            if (b.kind != shader::ResourceKind::Uniform || b.index != block.index) continue;
            if (b.stage == ShaderType::VERTEX) u.vertex = true;
            else u.fragment = true;
        }
        u.bytes.resize(block.size);
        command.uniforms.push_back(std::move(u));
    }
    if (command.uniforms.empty()) return;
    auto hasUniform = [&](std::string_view name) {
        return std::any_of(layout.blocks.begin(), layout.blocks.end(), [&](const auto& block) {
            return block.member_map.contains(name);
        });
    };
    state.clamp_coverage = hasUniform("g_MirageClampCoverage");
    scene.shaderValueUpdater->InitUniforms(state.desc->node, hasUniform);
    auto& custom = state.material->customShader;
    for (const auto& [name, value] : custom.shader->default_uniforms) SetUniform(state, command, name, value);
    for (const auto& [name, value] : custom.constValues) SetUniform(state, command, name, value);
}

gpu::PipelineKey MakeKey(const DrawState& draw, const SceneMesh::Submesh& mesh, bool hdr) {
    auto& material = *draw.material;
    auto& desc = *draw.desc;
    gpu::PipelineKey key;
    key.program = draw.program->key;
    key.samples = desc.samples;
    switch (material.blenmode) {
    case BlendMode::Additive: key.blend = gpu::Blend::Additive; break;
    case BlendMode::Translucent: key.blend = gpu::Blend::Translucent; break;
    case BlendMode::AlphaToCoverage: key.blend = gpu::Blend::Coverage; break;
    default: break;
    }
    key.topology = draw.mesh->Primitive() == MeshPrimitive::POINT ? gpu::Topology::Points :
        mesh.index_arrays.empty() ? gpu::Topology::Strip : gpu::Topology::Triangles;
    key.hdr = hdr;
    key.depth = desc.has_depth_attachment;
    const bool link = IsSpecLinkTex(desc.output);
    key.write_alpha = link || desc.camera_override ||
        !(desc.node->Camera().empty() || sstart_with(desc.node->Camera(), "global"));
    key.source_alpha_one = key.write_alpha && (material.name == "text" || desc.camera_override || link);
    const auto& inputs = draw.program->layout.input_location_map;
    for (unsigned i = 0; i < mesh.vertex_arrays.size(); ++i) {
        const auto& vertex = mesh.vertex_arrays[i];
        key.streams.push_back({ static_cast<uint32_t>(vertex.OneSizeOf()), vertex.InstanceRate() });
        for (const auto& [name, attr] : vertex.GetAttrOffsetMap()) {
            auto it = inputs.find(name);
            if (it == inputs.end()) continue;
            const auto& input = it->second;
            const bool integer = attr.attr.type >= VertexType::UINT1;
            auto type = integer ? gpu::Component::Unsigned : gpu::Component::Float;
            if (input.scalar == shader::Scalar::Signed && integer) type = gpu::Component::Signed;
            key.attributes.push_back({ input.location, i, static_cast<uint32_t>(attr.offset),
                SceneVertexArray::TypeCount(attr.attr.type), type });
        }
    }
    if (key.attributes.size() != inputs.size()) {
        const auto stream = static_cast<uint32_t>(key.streams.size());
        key.streams.push_back({ .stride = 32, .constant = true });
        for (const auto& [name, input] : inputs) {
            if (std::any_of(key.attributes.begin(), key.attributes.end(),
                            [&](const auto& a) { return a.location == input.location; })) continue;
            const auto type = input.scalar == shader::Scalar::Float ? gpu::Component::Float :
                              input.scalar == shader::Scalar::Signed ? gpu::Component::Signed :
                              gpu::Component::Unsigned;
            key.attributes.push_back({ input.location, stream, type == gpu::Component::Float ? 0u : 16u,
                                       input.components, type });
        }
    }
    return key;
}

gpu::Bytes AsBytes(const void* data, size_t size) {
    return { static_cast<const uint8_t*>(data), size };
}

void UpdateDraw(Scene& scene, DrawState& state, gpu::Command& command) {
    if (!state.transparent)
        command.color = { scene.clearColor[0], scene.clearColor[1], scene.clearColor[2], 1 };
    if (!command.pipeline) return;
    const auto& mesh = *state.mesh;
    auto& desc = *state.desc;
    const auto& part = mesh.Submeshes().at(desc.submesh_index);
    auto& material = *state.material;
    if (!command.uniforms.empty()) {
        if (material.customShader.dirty)
            for (const auto& [name, value] : material.customShader.constValues)
                SetUniform(state, command, name, value);
        scene.shaderValueUpdater->UpdateUniforms(desc.node, desc.sprites_map,
            [&](std::string_view name, std::span<const float> value) { SetUniform(state, command, name, value); },
            desc.render_view, desc.alpha_mode, desc.camera_override);
        if (state.clamp_coverage)
            SetUniform(state, command, "g_MirageClampCoverage",
                       ShaderValue(material.blenmode == BlendMode::Translucent ||
                                   UsesCoverage(material.blenmode) ? 1.f : 0.f));
    }
    for (size_t i = 0; i < command.samples.size(); ++i) {
        const auto& asset = state.sources[i];
        if (!asset || asset->slots.size() < 2) continue;
        auto& sample = command.samples[i];
        auto it = desc.sprites_map.find(sample.index);
        if (it != desc.sprites_map.end() && it->second.numFrames()) {
            size_t index = it->second.GetCurFrame().imageId;
            sample.texture = asset->slots[index < asset->slots.size() ? index : 0];
        }
    }
    command.instances = mesh.ParticleInstanced() ? mesh.ParticleInstanceCount() : 1;
    if (desc.hide_when_node_invisible && (!desc.node->Visible() ||
        (desc.node->AlphaSource() && !desc.node->AlphaSource()->Visible()))) command.instances = 0;
    uint32_t vertices = 0;
    for (size_t i = 0; i < part.vertex_arrays.size(); ++i) {
        const auto& v = part.vertex_arrays[i];
        if (v.InstanceRate()) command.instances = std::min(command.instances, uint32_t(v.VertexCount()));
        else if (!vertices) vertices = static_cast<uint32_t>(v.VertexCount());
        if (!command.vertices[i].storage) command.vertices[i].bytes = AsBytes(v.Data(), v.DataSizeOf());
        if (!v.VertexCount()) command.instances = 0;
    }
    if (part.index_arrays.empty()) {
        command.count = vertices;
    } else {
        const auto& indices = part.index_arrays.front();
        command.count = static_cast<uint32_t>(indices.RenderDataCount());
        if (!command.indices.storage)
            command.indices.bytes = AsBytes(indices.Data(), command.count * sizeof(uint32_t));
    }
    command.reuse = state.saved && state.saved->unchanged(command);
}

}

struct FrameEngine::Impl {
    gpu::Device device;
    RenderInitInfo config;
    FramePixels pending_readback;
    unsigned samples { 1 };
    bool loaded {}, error {}, explicit_clear {}, waiting {};
    std::vector<Item> items;
    std::vector<DrawState> draws;
    std::vector<gpu::Command> commands;
    std::vector<gpu::Command*> order;
    std::unordered_map<std::string, std::shared_ptr<Asset>> assets;
    std::unordered_map<std::string, Target> targets;
    std::map<StreamRecord, std::weak_ptr<gpu::Buffer>> streams;
    gpu::Image result, missing;
    std::vector<RenderOutput> outputs;
    std::vector<gpu::Output> destinations;
    std::vector<std::pair<std::string, Asset*>> players;
    std::vector<gpu::Video> videos;
    std::vector<std::shared_ptr<wavsen::video::Frame>> frames;

    void fail(std::string reason) {
        if (error || device.failed()) return;
        error = true;
        loaded = false;
        rstd_error("Metal: {}", reason);
        if (config.failure_callback) config.failure_callback(std::move(reason));
    }

    gpu::Storage storage(const void* object, uint64_t generation, gpu::Bytes bytes) {
        if (bytes.empty()) return {};
        StreamRecord key { object, generation, bytes.size(),
            std::hash<std::string_view> {}({ reinterpret_cast<const char*>(bytes.data()), bytes.size() }) };
        auto& ref = streams[key];
        if (auto old = ref.lock()) return old;
        auto value = device.buffer(bytes);
        if (!value) throw std::runtime_error("mesh buffer allocation failed");
        ref = value;
        return value;
    }

    void buffers(DrawState& state, gpu::Command& command) {
        state.saved.reset();
        auto& mesh = *state.mesh;
        const auto& part = mesh.Submeshes().at(state.desc->submesh_index);
        command.vertices.clear();
        command.indices = {};
        command.ranges.clear();
        for (const auto& vertex : part.vertex_arrays) {
            auto& v = command.vertices.emplace_back();
            if (!mesh.Dynamic() || vertex.StaticData())
                v.storage = storage(&vertex, vertex.DataGeneration(), AsBytes(vertex.Data(), vertex.DataSizeOf()));
        }
        if (state.constant_input) {
            static constexpr uint32_t values[] = { 0, 0, 0, 0x3f800000, 0, 0, 0, 1 };
            command.vertices.push_back({ .storage = storage(values, 0, AsBytes(values, sizeof(values))) });
        }
        if (!part.index_arrays.empty()) {
            const auto& idx = part.index_arrays.front();
            if (!mesh.Dynamic() || idx.StaticTopology())
                command.indices.storage = storage(&idx, idx.DataGeneration(), AsBytes(idx.Data(), idx.DataSizeOf()));
        }
        for (const auto& range : part.draw_ranges)
            command.ranges.push_back({ range.first_index, range.index_count });
    }

    std::shared_ptr<Asset> imported(Scene& scene, const SnapshotImportedTextureProvider& source,
                                    const TextureRequest& req) {
        auto key = source.ResolveImportedTextureKey(req);
        if (auto it = assets.find(key); it != assets.end()) return it->second;
        auto image = source.ParseImportedTexture(req);
        if (!image || image->slots.empty()) {
            rstd_warn("invalid texture {}, using placeholder", key);
            image = MakeMissingTexturePlaceholder(key);
        }
        auto asset = std::make_shared<Asset>();
        for (const auto& slot : image->slots) {
            if (slot.mipmaps.empty()) throw std::runtime_error("empty texture " + key);
            gpu::ImageDesc desc {
                .width = uint32_t(slot.width), .height = uint32_t(slot.height),
                .levels = uint32_t(slot.mipmaps.size()), .format = FormatOf(image->header.format)
            };
            SetSampler(desc, image->header.sample);
            std::vector<gpu::Level> levels;
            if (image->header.type == ImageType::VIDEO) {
                const auto& data = slot.mipmaps.front();
                desc.width = (uint32_t(data.width) + 1) & ~1u;
                desc.height = (uint32_t(data.height) + 1) & ~1u;
                desc.format = gpu::Format::RGBA;
                desc.levels = 1;
                desc.video = desc.render_target = true;
                asset->video = std::make_unique<media::VideoSource>(data, source.ResolveVideoPlayback(req),
                                                             config.video_hwdec != "none");
            } else {
                for (const auto& level : slot.mipmaps) {
                    if (level.size <= 0 || !level.data)
                        throw std::runtime_error("missing mip level in " + key);
                    levels.push_back({ uint32_t(level.width), uint32_t(level.height),
                                       { level.data.get(), size_t(level.size) } });
                }
            }
            text::FontFace* atlas = nullptr;
            if (desc.format == gpu::Format::R && levels.size() == 1 && image->slots.size() == 1) {
                if (auto* fonts = text::SceneFontCache(scene)) {
                    for (auto* face : fonts->Faces()) {
                        if (face->AtlasUrl() == key && face->AtlasPixels().data() == levels[0].bytes.data() &&
                            desc.width == face->Metrics().atlas_w && desc.height == face->Metrics().atlas_h) {
                            atlas = face;
                            break;
                        }
                    }
                }
            }
            gpu::Image texture;
            if (atlas) {
                asset->atlas = true;
                desc.render_target = true;
                texture = device.texture(desc);
                if (!device.updateAtlas(texture, atlas->AtlasPixels(), desc.width, 0, 0,
                                        desc.width, atlas->AtlasUsedRows()))
                    throw std::runtime_error("glyph upload failed: " + key);
                atlas->ClearDirtyRects();
            } else {
                texture = device.texture(desc, levels);
            }
            if (!texture) throw std::runtime_error("texture upload failed: " + key);
            asset->slots.push_back(std::move(texture));
            if (asset->video) break;
        }
        return assets.emplace(key, asset).first->second;
    }

    gpu::Image placeholder() {
        if (!missing) {
            std::array<uint32_t, 4> pixels;
            pixels.fill(0xffff00ff);
            gpu::Level level { 2, 2, AsBytes(pixels.data(), sizeof(pixels)) };
            missing = device.texture({ .width = 2, .height = 2 }, { &level, 1 });
            if (!missing) throw std::runtime_error("placeholder allocation failed");
        }
        return missing;
    }

    void allocateTargets(Scene& scene) {
        struct Life {
            gpu::ImageDesc desc;
            size_t first, last;
            bool transient;
        };
        std::map<std::string, Life> uses;
        auto use = [&](const TextureRequest& req, size_t i, bool discard) {
            if (!req.cache_key) return;
            if (auto it = uses.find(req.name); it != uses.end()) {
                it->second.last = i;
                return;
            }
            uses.emplace(req.name, Life { TargetDesc(*req.cache_key), i, i,
                                          discard && !req.persist && req.name != SpecTex_Default });
        };
        auto screen = MakeRenderTargetTextureRequest(SpecTex_Default, scene.renderTargets.at(std::string(SpecTex_Default)));
        use(screen, 0, false);
        for (size_t i = 0; i < items.size(); ++i) {
            auto* pass = items[i].pass;
            auto* draw = dynamic_cast<CustomShaderPass*>(pass);
            for (const auto& access : pass->textureRequestDiagnostics()) {
                if (!access.request) continue;
                const bool clear = draw && ((access.role == "depth" && draw->desc().clear_depth) ||
                    (access.role == "output" && (draw->desc().clear_output ||
                        (scene.renderTargets.at(draw->desc().output).force_clear && !draw->desc().preserve_output))));
                use(*access.request, i, clear || access.role == "copy-dst");
            }
        }
        std::vector<std::pair<std::string, Life>> ordered(uses.begin(), uses.end());
        std::sort(ordered.begin(), ordered.end(), [](const auto& a, const auto& b) {
            return a.second.first < b.second.first;
        });
        auto old = std::move(targets);
        targets.clear();
        struct Available { Target target; size_t last; };
        std::vector<Available> pool;
        std::unordered_set<gpu::Texture*> claimed;
        for (const auto& [name, life] : ordered) {
            Target target { life.desc };
            if (life.transient) {
                for (auto& entry : pool) {
                    if (entry.last < life.first && entry.target.desc == life.desc) {
                        target.image = entry.target.image;
                        entry.last = life.last;
                        break;
                    }
                }
            }
            if (!target.image) {
                auto it = old.find(name);
                if (it != old.end() && it->second.desc == life.desc && !claimed.contains(it->second.image.get()))
                    target.image = it->second.image;
                else target.image = device.texture(life.desc);
                if (!target.image) throw std::runtime_error("allocation failed for " + name);
                claimed.insert(target.image.get());
                if (life.transient) pool.push_back({ target, life.last });
            }
            targets.emplace(name, std::move(target));
        }
        result = targets.at(screen.name).image;
    }

    void bind(Scene& scene, const SnapshotImportedTextureProvider& provider, DrawState& state,
              gpu::Command& command) {
        state.saved.reset();
        auto& desc = *state.desc;
        command.samples.clear();
        state.sources.clear();
        for (const auto& b : state.program->layout.bindings) {
            if (b.kind != shader::ResourceKind::Texture) continue;
            if (b.shape != shader::TextureShape::Image2D)
                throw std::runtime_error("unsupported texture shape " + b.name + " in " + command.name);
            for (uint32_t i = b.index; i < b.index + b.count; ++i) {
                std::shared_ptr<Asset> asset;
                gpu::Image texture;
                if (i < desc.texture_bindings.size()) {
                    const auto& ref = desc.texture_bindings[i];
                    if (IsSpecTex(ref.name)) {
                        if (auto it = targets.find(ref.name); it != targets.end()) texture = it->second.image;
                    } else if (!ref.empty()) {
                        asset = imported(scene, provider, ref.request.value_or(MakeImportedTextureRequest(ref.name)));
                        texture = asset->slots.front();
                    }
                }
                if (!texture) texture = placeholder();
                if (texture == command.output) throw std::runtime_error("target sampled while rendering " + desc.output);
                command.samples.push_back({ i, b.stage == ShaderType::VERTEX, b.stage == ShaderType::FRAGMENT,
                                            std::move(texture) });
                state.sources.push_back(std::move(asset));
            }
        }
    }

    static gpu::PipelineRequest pipelineFor(const DrawState& draw, bool hdr) {
        const auto& vs = draw.program->vertex;
        const auto& fs = draw.program->fragment;
        const auto& part = draw.mesh->Submeshes().at(draw.desc->submesh_index);
        return { MakeKey(draw, part, hdr), { vs.source, vs.entry, vs.fast_math },
                 { fs.source, fs.entry, fs.fast_math } };
    }

    void prepareDraw(Scene& scene, const SnapshotImportedTextureProvider& provider, Item& item,
                     DrawState& draw, gpu::Command& cmd, std::vector<gpu::PipelineRequest>& pipelines) {
        auto& desc = *draw.desc;
        auto& rt = scene.renderTargets.at(desc.output);
        const bool force_clear = rt.force_clear && !desc.preserve_output;
        draw.transparent = desc.transparent_clear || force_clear;
        cmd.clear = desc.clear_output || force_clear;
        cmd.clear_depth = desc.clear_depth;
        cmd.output = targets.at(desc.output).image;
        if (desc.output_msaa_request) cmd.multisample = targets.at(desc.output_msaa_request->name).image;
        if (desc.depth_request) cmd.depth = targets.at(desc.depth_request->name).image;
        if (desc.clear_only) return;
        draw.mesh = desc.node ? desc.node->Mesh() : nullptr;
        if (!draw.mesh) throw std::runtime_error("missing mesh in " + item.name);
        const auto& part = draw.mesh->Submeshes().at(desc.submesh_index);
        auto& mat = *draw.mesh->MaterialSlots().at(part.material_slot);
        draw.material = &mat;
        const auto& shader = mat.customShader.shader;
        if (!shader || !shader->program) throw std::runtime_error("missing shader for " + item.name);
        draw.program = shader->program;
        cmd.name = shader->name;
        auto& request = pipelines.emplace_back(pipelineFor(draw, rt.hdr_format));
        request.destination = &cmd.pipeline;
        request.cache_hit = &item.cache_hit;
        draw.constant_input = request.key.streams.size() > part.vertex_arrays.size();
        cmd.depth_test = mat.depth_test && bool(cmd.depth);
        cmd.depth_write = EffectiveDepthWrite(mat) && cmd.depth_test;
        cmd.cull = mat.cull_mode == CullMode::Back ? gpu::Cull::Back :
                   mat.cull_mode == CullMode::Front ? gpu::Cull::Front : gpu::Cull::None;
        buffers(draw, cmd);
        bind(scene, provider, draw, cmd);
        InitUniforms(scene, draw, cmd);
    }

    void trim(Scene& scene) {
        std::erase_if(assets, [](const auto& entry) { return entry.second.use_count() == 1; });
        players.clear();
        for (auto& [name, asset] : assets)
            if (asset->video) players.emplace_back(name, asset.get());
        std::erase_if(streams, [](const auto& entry) { return entry.second.expired(); });
        if (auto* fonts = text::SceneFontCache(scene)) {
            std::vector<std::string> keys;
            for (const auto& [name, asset] : assets) keys.push_back(name);
            for (const auto* material : scene.ResourceIndex().Materials())
                if (material) keys.insert(keys.end(), material->textures.begin(), material->textures.end());
            fonts->TrimUnusedFaces(keys, [&](std::string_view key) {
                if (scene.imageParser) scene.imageParser->ReleaseSyntheticImage(key);
                scene.textures.erase(std::string(key));
            });
        }
    }

    void orderPasses() {
        order.clear();
        order.reserve(commands.size());
        std::vector<gpu::Command*> pending;
        std::unordered_set<gpu::Texture*> inputs;
        auto flush = [&] {
            order.insert(order.end(), pending.begin(), pending.end());
            pending.clear();
            inputs.clear();
        };
        const bool group = samples == 1 && !std::getenv("SCENERENDERER_DIAGNOSTICS_DIR");
        for (auto& cmd : std::span(commands).subspan(explicit_clear ? 0 : 1)) {
            if (!group || cmd.copy || cmd.depth || cmd.multisample) {
                if (!pending.empty()) flush();
            } else if (cmd.output == result) {
                pending.push_back(&cmd);
                for (const auto& sample : cmd.samples) inputs.insert(sample.texture.get());
                continue;
            } else if (!pending.empty() && (inputs.contains(cmd.output.get()) ||
                       std::any_of(cmd.samples.begin(), cmd.samples.end(),
                                   [&](const auto& s) { return s.texture == result; }))) {
                flush();
            }
            order.push_back(&cmd);
        }
        if (!pending.empty()) flush();
        gpu::Command* prev = nullptr;
        for (auto* cmd : order) {
            cmd->merge = prev && !cmd->copy && !prev->copy && !cmd->clear && !cmd->clear_depth &&
                cmd->output == prev->output && cmd->depth == prev->depth && cmd->multisample == prev->multisample;
            prev = cmd;
        }
    }

    void merge() {
        explicit_clear = true;
        for (size_t i = 1; i < commands.size(); ++i) {
            auto& cmd = commands[i];
            if (cmd.copy == result || std::any_of(cmd.samples.begin(), cmd.samples.end(),
                    [&](const auto& sample) { return sample.texture == result; })) break;
            if (cmd.output != result) continue;
            explicit_clear = false;
            if (!cmd.copy && !cmd.clear) {
                cmd.clear = true;
                draws[i - 1].transparent = false;
            }
            break;
        }
        orderPasses();
        std::unordered_map<gpu::Texture*, size_t> writers;
        for (const auto& cmd : commands) ++writers[cmd.output.get()];
        for (size_t i = 1; i < commands.size(); ++i) {
            auto& cmd = commands[i];
            auto& draw = draws[i - 1];
            draw.saved.reset();
            if (cmd.pipeline && cmd.clear && !cmd.depth && !cmd.multisample &&
                cmd.output != result && writers.at(cmd.output.get()) == 1 && !draw.mesh->Dynamic() &&
                (cmd.indices.storage || draw.mesh->Submeshes().at(draw.desc->submesh_index).index_arrays.empty()) &&
                std::all_of(cmd.vertices.begin(), cmd.vertices.end(), [](const auto& v) { return bool(v.storage); }) &&
                std::all_of(draw.sources.begin(), draw.sources.end(), [](const auto& source) {
                    return source && !source->video && !source->atlas && source->slots.size() == 1;
                }))
                draw.saved.emplace();
        }
        std::unordered_set<gpu::Texture*> depth_loads;
        bool samples_needed = false, resolved_needed = true;
        for (auto it = commands.rbegin(); it != commands.rend(); ++it) {
            auto& cmd = *it;
            if (cmd.depth) {
                cmd.store_depth = depth_loads.contains(cmd.depth.get());
                if (cmd.clear_depth) depth_loads.erase(cmd.depth.get());
                else depth_loads.insert(cmd.depth.get());
            }
            if (cmd.output == result) {
                cmd.store_samples = samples_needed;
                cmd.resolve_samples = resolved_needed || !samples_needed;
                samples_needed = cmd.multisample && !cmd.clear;
                resolved_needed = false;
            }
            if (cmd.copy == result) resolved_needed = true;
            for (const auto& sample : cmd.samples)
                if (sample.texture == result) resolved_needed = true;
        }
        for (size_t i = order.size(); i > 1; --i)
            if (order[i - 1]->merge) order[i - 2]->resolve_samples = order[i - 1]->resolve_samples;
    }

    void prepare(Scene& scene, const RenderSceneSnapshot& snapshot) {
        loaded = false;
        try {
            ResolveSizes(scene, config.width, config.height, samples);
            for (auto& item : items) {
                if (auto* pass = dynamic_cast<CopyPass*>(item.pass)) {
                    pass->finalizeResourceRequests(scene);
                    auto& src = scene.renderTargets.at(pass->desc().src);
                    auto& dst = scene.renderTargets.at(pass->desc().dst);
                    if (pass->desc().dst_matches_src) {
                        dst = src;
                        dst.sample_count = 1;
                        dst.bind.enable = false;
                        dst.allowReuse = true;
                    }
                    src.transfer_source = true;
                    dst.transfer_destination = true;
                }
            }
            for (auto& item : items) item.pass->finalizeResourceRequests(scene);
            allocateTargets(scene);
            SnapshotImportedTextureProvider provider(snapshot, scene.imageParser.get());
            order.clear();
            auto previous = std::move(commands);
            commands.clear();
            commands.resize(items.size() + 1);
            draws.clear();
            draws.resize(items.size());
            std::vector<gpu::PipelineRequest> pipelines;
            pipelines.reserve(items.size());
            auto& pre = commands.front();
            pre.output = result;
            pre.clear = true;
            for (size_t i = 0; i < items.size(); ++i) {
                auto& cmd = commands[i + 1];
                auto& item = items[i];
                if (auto* pass = dynamic_cast<CopyPass*>(item.pass)) {
                    cmd.copy = targets.at(pass->desc().src).image;
                    cmd.output = targets.at(pass->desc().dst).image;
                } else {
                    auto& state = draws[i];
                    state.desc = &static_cast<CustomShaderPass*>(item.pass)->desc();
                    prepareDraw(scene, provider, item, state, cmd, pipelines);
                }
            }
            device.finishUpload();
            if (!device.preparePipelines(pipelines))
                throw std::runtime_error("unable to prepare Metal material pipelines");
            merge();
            previous.clear();
            trim(scene);
            loaded = true;
        } catch (const std::exception& e) {
            fail(e.what());
        }
    }

    void updateFonts(Scene& scene) {
        auto* fonts = text::SceneFontCache(scene);
        if (!fonts) return;
        for (auto* face : fonts->Faces()) {
            if (!face || face->DirtyRects().empty()) continue;
            auto it = assets.find(face->AtlasUrl());
            if (it != assets.end()) {
                auto rects = face->DirtyRects();
                uint32_t x = rects.front().x, y = rects.front().y, end_x = 0, end_y = 0;
                for (auto& rect : rects) {
                    x = std::min(x, rect.x);
                    y = std::min(y, rect.y);
                    end_x = std::max(end_x, rect.x + rect.w);
                    end_y = std::max(end_y, rect.y + rect.h);
                }
                if (!device.updateAtlas(it->second->slots.front(), face->AtlasPixels(),
                        face->Metrics().atlas_w, x, y, end_x - x, end_y - y))
                    throw std::runtime_error("glyph update failed");
            }
            face->ClearDirtyRects();
        }
    }

    void updateVideos(double dt) {
        videos.clear();
        frames.clear();
        for (const auto& [name, asset] : players) asset->video->schedule(dt);
        for (const auto& [name, asset] : players) {
            if (!asset->video->prepare(config.manual_frames, asset->slots.front(), videos, frames))
                throw std::runtime_error("video unavailable: " + name);
        }
    }

    bool submit(gpu::Frame& frame, bool present) {
        frame.result = result;
        if (present) {
            outputs.clear();
            destinations.clear();
            if (config.outputs) config.outputs(outputs);
            for (auto& output : outputs)
                destinations.push_back({ std::move(output.layer), output.metalfx,
                                          std::move(output.prepared), std::move(output.presented) });
            frame.outputs = destinations;
            waiting = false;
            frame.waiting_for_drawable = &waiting;
        }
        return device.submit(frame);
    }

    bool draw(Scene& scene, double dt, std::shared_ptr<void> target, std::function<void(bool)> completed) {
        if (!loaded || error || device.failed()) return false;
        try {
            updateVideos(dt);
            updateFonts(scene);
            commands[0].color = { scene.clearColor[0], scene.clearColor[1], scene.clearColor[2], 1 };
            for (size_t i = 0; i < draws.size(); ++i)
                if (draws[i].desc) UpdateDraw(scene, draws[i], commands[i + 1]);
            for (auto& draw : draws) {
                if (draw.material) draw.material->customShader.dirty = false;
                if (draw.mesh && draw.mesh->Dynamic()) draw.mesh->ConsumeDirtyFlags(SceneMeshDirtyData);
            }
            gpu::Frame frame;
            frame.commands = order;
            frame.videos = videos;
            frame.pixel_buffer = std::move(target);
            frame.completed = std::move(completed);
            frame.readback = std::exchange(pending_readback, {});
            if (!frame.readback && config.readback) frame.readback = config.readback();
            return submit(frame, true);
        } catch (const std::exception& e) {
            fail(e.what());
            return false;
        }
    }
};

FrameEngine::FrameEngine(): pImpl(std::make_unique<Impl>()) {}
FrameEngine::~FrameEngine() = default;

bool FrameEngine::init(RenderInitInfo config) {
    auto& p = *pImpl;
    p.config = std::move(config);
    if (!p.device.start(p.config.cache_dir, p.config.failure_callback)) return false;
    p.samples = p.device.sampleCount(p.config.msaa_samples);
    rstd_info("Metal scene target {}x{}, {}x MSAA", p.config.width, p.config.height, p.samples);
    if (!p.config.width || !p.config.height || p.config.width > 16384 || p.config.height > 16384) {
        p.fail("invalid rendering extent");
        return false;
    }
    return true;
}

void FrameEngine::destroy() { pImpl.reset(); }
bool FrameEngine::drawFrame(Scene& scene, double dt, std::shared_ptr<void> target,
                            std::function<void(bool)> completed) {
    return pImpl->draw(scene, dt, std::move(target), std::move(completed));
}
bool FrameEngine::waitingForDrawable() const { return pImpl->waiting && !failed(); }
bool FrameEngine::replayFrame(FramePixels readback) {
    if (!readyToDraw()) return false;
    gpu::Frame frame;
    const bool present = !readback;
    if (!readback && pImpl->config.readback) readback = pImpl->config.readback();
    frame.readback = std::move(readback);
    return pImpl->submit(frame, present);
}
void FrameEngine::requestReadback(FramePixels callback) { pImpl->pending_readback = std::move(callback); }
void FrameEngine::flushPendingFrame() { pImpl->device.wait(); }
bool FrameEngine::failed() const { return pImpl->error || pImpl->device.failed(); }
bool FrameEngine::readyToDraw() const { return pImpl->loaded && !failed(); }

bool FrameEngine::resize(uint32_t width, uint32_t height) {
    auto& config = pImpl->config;
    if (!width || !height || width > 16384 || height > 16384 ||
        (width == config.width && height == config.height)) return false;
    config.width = width;
    config.height = height;
    return true;
}

void FrameEngine::clearLastRenderGraph(RenderGraphResourceRetention retention) {
    auto& p = *pImpl;
    p.loaded = false;
    p.items.clear();
    p.draws.clear();
    p.order.clear();
    if (retention == RenderGraphResourceRetention::ReleaseSceneTextures) {
        p.commands.clear();
        p.players.clear();
        p.assets.clear();
        p.targets.clear();
        p.result.reset();
        p.streams.clear();
    }
}

void FrameEngine::compileRenderGraph(Scene& scene, rg::RenderGraph& graph,
                                     const RenderSceneSnapshot& snapshot) {
    auto& p = *pImpl;
    auto order = graph.topologicalOrder();
    auto releases = graph.getTextureReleaseKeys(order);
    p.items.clear();
    p.items.reserve(order.size());
    for (size_t i = 0; i < order.size(); ++i) {
        auto id = order[i];
        auto* pass = dynamic_cast<RenderPass*>(graph.getPass(id));
        auto state = graph.passState(id);
        if (!pass || !state) {
            p.fail("invalid frame graph pass");
            return;
        }
        p.items.push_back({ pass, id, state->name, state->type, std::move(releases[i]) });
    }
    p.prepare(scene, snapshot);
}

void FrameEngine::refreshPreparedResources(Scene& scene, const RenderSceneSnapshot& snapshot) {
    pImpl->prepare(scene, snapshot);
}

bool FrameEngine::acceptsShader(Scene& scene, const SceneMaterial& material, const SceneShader& shader) {
    if (!shader.program) return false;
    for (const auto& binding : shader.program->layout.bindings)
        if (binding.kind == shader::ResourceKind::Texture &&
            binding.shape != shader::TextureShape::Image2D) return false;
    auto& p = *pImpl;
    std::vector<gpu::PipelineRequest> pipelines;
    for (const auto& draw : p.draws) {
        if (draw.material != &material) continue;
        DrawState candidate;
        candidate.desc = draw.desc;
        candidate.mesh = draw.mesh;
        candidate.material = draw.material;
        candidate.program = shader.program;
        auto it = scene.renderTargets.find(draw.desc->output);
        if (it == scene.renderTargets.end() ||
            draw.desc->submesh_index >= draw.mesh->Submeshes().size()) return false;
        pipelines.push_back(Impl::pipelineFor(candidate, it->second.hdr_format));
    }
    return p.device.preparePipelines(pipelines);
}

bool FrameEngine::refreshPreparedMaterial(Scene& scene, const RenderSceneSnapshot& snapshot,
                                          SceneMaterialId material, PassInvalidationFlags flags) {
    if (!(flags & ToPassInvalidationFlags(PassInvalidation::Pipeline)))
        return refreshPreparedMaterialTextures(scene, snapshot, material);
    auto& p = *pImpl;
    if (!p.loaded) return false;
    auto* changed = scene.ResourceIndex().material(material);
    if (!changed) return false;
    try {
        std::vector<size_t> indices;
        for (size_t i = 0; i < p.draws.size(); ++i) {
            if (p.draws[i].material != changed) continue;
            auto* pass = p.items[i].pass;
            if ((flags & ToPassInvalidationFlags(PassInvalidation::Resources)) &&
                pass->refreshMaterialTextureBindings(snapshot).requires_graph_rebuild) return false;
            if (pass->finalizeResourceRequests(scene) & ToPassInvalidationFlags(PassInvalidation::Attachments)) {
                p.prepare(scene, snapshot);
                return p.loaded;
            }
            indices.push_back(i);
        }
        if (indices.empty()) return true;
        SnapshotImportedTextureProvider provider(snapshot, scene.imageParser.get());
        std::vector<gpu::PipelineRequest> pipelines;
        std::vector<DrawState> draws(indices.size());
        std::vector<gpu::Command> commands(indices.size());
        for (size_t n = 0; n < indices.size(); ++n) {
            auto i = indices[n];
            draws[n].desc = p.draws[i].desc;
            p.prepareDraw(scene, provider, p.items[i], draws[n], commands[n], pipelines);
        }
        if (!p.device.preparePipelines(pipelines)) return false;
        for (size_t n = 0; n < indices.size(); ++n) {
            p.draws[indices[n]] = std::move(draws[n]);
            p.commands[indices[n] + 1] = std::move(commands[n]);
        }
        p.merge();
        p.trim(scene);
        return true;
    } catch (const std::exception& e) {
        rstd_warn("Metal material refresh failed: {}", e.what());
        return false;
    }
}

bool FrameEngine::refreshPreparedMaterialTextures(Scene& scene, const RenderSceneSnapshot& snapshot,
                                                  SceneMaterialId id) {
    return refreshPreparedMaterialTextures(scene, snapshot, std::span(&id, 1));
}

bool FrameEngine::refreshPreparedMaterialTextures(Scene& scene, const RenderSceneSnapshot& snapshot,
                                                  std::span<const SceneMaterialId> ids) {
    auto& p = *pImpl;
    if (!p.loaded) return false;
    SnapshotImportedTextureProvider provider(snapshot, scene.imageParser.get());
    std::unordered_set<const SceneMaterial*> changed;
    for (auto id : ids) changed.insert(scene.ResourceIndex().material(id));
    try {
        for (size_t i = 0; i < p.draws.size(); ++i) {
            auto& draw = p.draws[i];
            if (!draw.material || !changed.contains(draw.material)) continue;
            auto refresh = p.items[i].pass->refreshMaterialTextureBindings(snapshot);
            if (refresh.requires_graph_rebuild) return false;
            p.bind(scene, provider, draw, p.commands[i + 1]);
        }
        p.trim(scene);
        return true;
    } catch (const std::exception& e) {
        p.fail(e.what());
        return false;
    }
}

void FrameEngine::refreshPreparedMesh(Scene& scene, const RenderSceneSnapshot&, SceneMeshId mesh,
                                      PassInvalidationFlags) {
    auto& p = *pImpl;
    if (!p.loaded) return;
    auto* changed = scene.ResourceIndex().mesh(mesh);
    if (!changed || changed->Dynamic()) return;
    try {
        for (size_t i = 0; i < p.draws.size(); ++i) {
            auto& draw = p.draws[i];
            if (draw.material && draw.mesh == changed) p.buffers(draw, p.commands[i + 1]);
        }
    } catch (const std::exception& e) {
        p.fail(e.what());
    }
}

std::vector<PreparedPassDiagnostic> FrameEngine::preparedPassDiagnostics() const {
    std::vector<PreparedPassDiagnostic> diagnostics;
    auto& p = *pImpl;
    if (!p.loaded) return diagnostics;
    for (size_t i = 0; i < p.items.size(); ++i) {
        const auto& item = p.items[i];
        diagnostics.push_back({
            .graph_node = item.id, .pass_name = item.name, .pass_type = item.type,
            .render_item = item.pass->renderItemId(), .pipeline_cache_hit = item.cache_hit,
            .merged = p.commands[i + 1].merge,
            .samples = p.draws[i].desc ? p.draws[i].desc->samples : 1,
            .release_textures = item.releases, .texture_requests = item.pass->textureRequestDiagnostics(),
            .prepared = true
        });
    }
    return diagnostics;
}

void FrameEngine::UpdateCameraFillMode(Scene& scene, FillMode fill) {
    UpdateCameraFillModeForExtent(scene, fill, pImpl->config.width, pImpl->config.height);
}

std::array<bool, 2> FrameEngine::UpdateCameraPosition(Scene& scene, FillMode fill,
                                                      WallpaperPosition position) {
    return UpdateCameraPositionForExtent(scene, fill, position, pImpl->config.width, pImpl->config.height);
}
}
