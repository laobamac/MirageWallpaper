//
//  MetalDevice.hpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#pragma once

#include <array>
#include <compare>
#include <string_view>
#include <cstdint>
#include <functional>
#include <memory>
#include <span>
#include <string>
#include <vector>

namespace mirage::metal {

struct Texture;
struct Buffer;
struct Pipeline;
using Image = std::shared_ptr<Texture>;
using Storage = std::shared_ptr<Buffer>;
using State = std::shared_ptr<Pipeline>;
using Bytes = std::span<const uint8_t>;
using Readback = std::function<void(const uint8_t*, uint32_t, uint32_t)>;

enum class Format : uint8_t { BC1, BC2, BC3, BC7, RGB, RGBA, RG, R, HDR, Depth };
enum class Blend : uint8_t { Disabled, Translucent, Additive, Coverage };
enum class Cull : uint8_t { None, Front, Back };
enum class Topology : uint8_t { Strip, Triangles, Points };
enum class Component : uint8_t { Float, Signed, Unsigned };

struct ImageDesc {
    uint32_t width {}, height {}, levels { 1 }, samples { 1 };
    Format format { Format::RGBA };
    bool render_target {}, copy_source {}, video {};
    bool repeat_x {}, repeat_y {}, linear_mag { true }, linear_min { true };
    bool operator==(const ImageDesc&) const = default;
};

struct Level {
    uint32_t width {}, height {};
    Bytes bytes;
};

struct Attribute {
    uint32_t location {}, stream {}, offset {}, count {};
    Component component {};
    auto operator<=>(const Attribute&) const = default;
};

struct Stream {
    uint32_t stride {};
    bool instanced {}, constant {};
    auto operator<=>(const Stream&) const = default;
};

struct PipelineKey {
    std::string program;
    std::vector<Attribute> attributes;
    std::vector<Stream> streams;
    uint32_t samples { 1 };
    Blend blend {};
    Topology topology {};
    bool hdr {}, depth {}, write_alpha {}, source_alpha_one {};
    auto operator<=>(const PipelineKey&) const = default;
};

struct Function {
    std::string_view source;
    std::string_view entry;
    bool fast_math {};
};

struct PipelineRequest {
    PipelineKey key;
    Function vertex, fragment;
    State* destination {};
    bool* cache_hit {};
};

struct Data {
    Storage storage;
    Bytes bytes;
};

struct Uniform {
    uint32_t index {};
    bool vertex {}, fragment {};
    std::vector<uint8_t> bytes;
    bool operator==(const Uniform&) const = default;
};

struct Sample {
    uint32_t index {};
    bool vertex {}, fragment {};
    Image texture;
};

struct Range {
    uint32_t first {}, count {};
};

struct Command {
    Image output, multisample, depth, copy;
    State pipeline;
    std::vector<Sample> samples;
    std::vector<Uniform> uniforms;
    std::vector<Data> vertices;
    std::vector<Range> ranges;
    Data indices;
    std::array<float, 4> color {};
    uint32_t count {}, instances { 1 };
    Cull cull {};
    bool clear {}, clear_depth {}, depth_test {}, depth_write {}, merge {}, reuse {};
    bool store_depth {}, store_samples { true }, resolve_samples { true };
    std::string name;
};

struct Video {
    Image output;
    std::shared_ptr<void> pixel_buffer;
    Bytes planes;
    uint32_t width {}, height {}, space {}, range {};
    std::function<bool(Video&)> fallback;
};

struct Output {
    std::shared_ptr<void> layer;
    bool metalfx {};
    std::function<void()> prepared, presented;
};

struct Frame {
    std::span<const Command* const> commands;
    std::span<const Video> videos;
    std::span<const Output> outputs;
    bool* waiting_for_drawable {};
    Image result;
    std::shared_ptr<void> pixel_buffer;
    Readback readback;
    std::function<void(bool)> completed;
};

class Device {
public:
    Device();
    ~Device();
    Device(const Device&) = delete;
    Device& operator=(const Device&) = delete;

    bool start(std::string cache, std::function<void(std::string)> failure, void* queue = nullptr);
    static uint64_t defaultRegistryID();
    Image importTexture(void* texture, bool& tracked);
    uint32_t sampleCount(uint32_t requested) const;
    Image texture(const ImageDesc&, std::span<const Level> data = {});
    bool updateAtlas(const Image&, Bytes, unsigned stride, unsigned x, unsigned y,
                     unsigned width, unsigned height);
    Storage buffer(Bytes);
    bool preparePipelines(std::span<const PipelineRequest> requests);
    void finishUpload();
    bool submit(const Frame&);
    bool failed() const;
    void wait();

private:
    struct Impl;
    std::unique_ptr<Impl> impl;
};

}
