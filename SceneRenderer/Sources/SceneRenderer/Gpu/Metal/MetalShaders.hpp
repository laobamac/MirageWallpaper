//
//  MetalShaders.hpp
//  Mirage Wallpaper
//
//  Created on 2026/12/30.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#pragma once

namespace mirage::metal {
inline constexpr char ShaderSource[] = R"msl(
#include <metal_stdlib>
using namespace metal;

struct Quad {
    float4 position [[position]];
    float2 uv;
};

vertex Quad fullscreen(uint index [[vertex_id]]) {
    float2 uv = float2((index << 1u) & 2u, index & 2u);
    return { float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0), uv };
}

fragment float4 sample_quad(Quad in [[stage_in]], texture2d<float> image [[texture(0)]]) {
    constexpr sampler linear_filter(filter::linear, address::clamp_to_edge);
    return image.sample(linear_filter, in.uv, level(0));
}

struct Vertex {
    float3 position [[attribute(0)]];
    float2 uv [[attribute(1)]];
};

struct TextVertex {
    float3 position [[attribute(0)]];
    float2 uv [[attribute(1)]];
    float4 color [[attribute(2)]];
};

struct TextOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
};

struct TextUniforms { float4x4 mvp; float alpha; };

vertex TextOut text_vertex(TextVertex in [[stage_in]], constant TextUniforms& u [[buffer(0)]]) {
    return { u.mvp * float4(in.position, 1), in.uv, float4(in.color.rgb, in.color.a * u.alpha) };
}

fragment float4 text_fragment(TextOut in [[stage_in]], texture2d<float> atlas [[texture(0)]],
                              sampler s [[sampler(0)]]) {
    return float4(in.color.rgb, in.color.a * atlas.sample(s, in.uv).r);
}

struct BackgroundIn { float3 position [[attribute(0)]]; };
struct BackgroundOut { float4 position [[position]]; float4 projected; };
struct BackgroundUniforms { float4x4 mvp; float4x4 effect; };

vertex BackgroundOut background_vertex(BackgroundIn in [[stage_in]],
                                       constant BackgroundUniforms& u [[buffer(0)]]) {
    const float4 p = float4(in.position, 1);
    return { u.mvp * p, u.effect * p };
}

fragment float4 background_fragment(BackgroundOut in [[stage_in]],
                                    texture2d<float> image [[texture(0)]], sampler s [[sampler(0)]]) {
    float2 uv = in.projected.xy / in.projected.w * 0.5 + 0.5;
    return float4(image.sample(s, uv).rgb, 0.0);
}

vertex Quad grade_vertex(Vertex in [[stage_in]]) {
    return { float4(in.position.x, -in.position.y, 0, 1), in.uv };
}

float3 limit_color(float3 c, float hdr) { return hdr > 0.5 ? max(c, 0.0) : saturate(c); }

fragment float4 grade_fragment(Quad in [[stage_in]], texture2d<float> image [[texture(0)]],
                               sampler s [[sampler(0)]], constant float4& u [[buffer(0)]]) {
    float4 source = image.sample(s, in.uv);
    float3 c = source.a > 0.0 ? source.rgb / source.a : float3(0.0);
    float gray = dot(c, float3(0.213, 0.715, 0.072));
    c = limit_color(mix(float3(gray), c, u.z), u.w);
    c = limit_color((c - 0.5) * u.y + 0.5, u.w);
    return float4(limit_color(c * u.x, u.w) * source.a, source.a);
}

struct Matrix { float4 red; float4 green; float4 blue; float4 offset; };

kernel void decode_video(texture2d<float> y [[texture(0)]], texture2d<float> uv [[texture(1)]],
                         texture2d<float, access::write> result [[texture(2)]],
                         constant Matrix& m [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= result.get_width() || p.y >= result.get_height()) return;
    constexpr sampler linear_filter(filter::linear, address::clamp_to_edge);
    float2 coord = (float2(p) + 0.5) / float2(result.get_width(), result.get_height());
    float3 src = float3(y.sample(linear_filter, coord).r, uv.sample(linear_filter, coord).rg) + m.offset.xyz;
    float3 rgb = float3(dot(src, m.red.xyz), dot(src, m.green.xyz), dot(src, m.blue.xyz));
    result.write(float4(saturate(rgb), 1.0), p);
}
)msl";
}
