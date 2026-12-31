//
//  BuiltinShaders.hpp
//  Mirage Wallpaper
//
//  Created on 2026/12/31.
//  Copyright © 2026 王孝慈. All rights reserved.
//

#pragma once

namespace mirage::vulkan {

constexpr const char* kTextShaderHlsl = R"hlsl(
[[vk::binding(0, 0)]] cbuffer ww_Uniforms {
    column_major float4x4 g_ModelViewProjectionMatrix;
    float g_Alpha;
};

struct VSInput {
    float3 a_Position : a_Position;
    float2 a_TexCoord : a_TexCoord;
    float4 a_Color    : a_Color;
};
struct PSInput {
    float4 sv_pos : SV_Position;
    float2 v_uv   : TEXCOORD0;
    float4 v_col  : COLOR0;
};

PSInput main_vs(VSInput i) {
    PSInput o;
    o.sv_pos = mul(g_ModelViewProjectionMatrix, float4(i.a_Position, 1.0));
    o.v_uv   = i.a_TexCoord;
    o.v_col  = i.a_Color;
    return o;
}

[[vk::combinedImageSampler]][[vk::binding(1, 0)]]
Texture2D<float4> g_Texture0;
[[vk::combinedImageSampler]][[vk::binding(1, 0)]]
SamplerState g_Texture0_sampler;

float4 main_ps(PSInput i) : SV_Target {
    float a = g_Texture0.Sample(g_Texture0_sampler, i.v_uv).r;
    return float4(i.v_col.rgb, i.v_col.a * a * g_Alpha);
}
)hlsl";

constexpr const char* kTextCopyBackgroundShaderHlsl = R"hlsl(
[[vk::binding(0, 0)]] cbuffer ww_Uniforms {
    column_major float4x4 g_ModelViewProjectionMatrix;
    column_major float4x4 g_EffectModelViewProjectionMatrix;
};

struct VSInput {
    float3 a_Position : a_Position;
    float2 a_TexCoord : a_TexCoord;
};
struct PSInput {
    float4 sv_pos : SV_Position;
    float4 v_proj : TEXCOORD0;
};

PSInput main_vs(VSInput i) {
    float4 pos = float4(i.a_Position, 1.0);
    PSInput o;
    o.sv_pos = mul(g_ModelViewProjectionMatrix, pos);
    o.v_proj = mul(g_EffectModelViewProjectionMatrix, pos);
    return o;
}

[[vk::combinedImageSampler]][[vk::binding(1, 0)]]
Texture2D<float4> g_Texture0;
[[vk::combinedImageSampler]][[vk::binding(1, 0)]]
SamplerState g_Texture0_sampler;

float4 main_ps(PSInput i) : SV_Target {
    float2 uv = (i.v_proj.xy / i.v_proj.w) * 0.5 + 0.5;
    return float4(g_Texture0.Sample(g_Texture0_sampler, uv).rgb, 0.0);
}
)hlsl";

constexpr const char* kColorVertex = R"glsl(#version 450
layout(location=0) in vec3 a_Position;
layout(location=1) in vec2 a_TexCoord;
layout(location=0) out vec2 uv;
void main() { gl_Position=vec4(a_Position.x,-a_Position.y,0,1); uv=a_TexCoord; }
)glsl";
constexpr const char* kColorFragment = R"glsl(#version 450
layout(location=0) in vec2 uv;
layout(location=0) out vec4 result;
layout(set=0,binding=1) uniform sampler2D g_Texture0;
layout(set=0,binding=0,std140) uniform ColorSettings { vec4 g_MirageColor; };
vec3 limitColor(vec3 c) { return g_MirageColor.w>0.5 ? max(c,vec3(0)) : clamp(c,0,1); }
void main() {
    vec4 source=texture(g_Texture0,uv);
    vec3 c=source.a>0.0 ? source.rgb/source.a : vec3(0);
    float gray=dot(c,vec3(0.213,0.715,0.072));
    c=limitColor(mix(vec3(gray),c,g_MirageColor.z));
    c=limitColor((c-0.5)*g_MirageColor.y+0.5);
    c=limitColor(c*g_MirageColor.x);
    result=vec4(c*source.a,source.a);
}
)glsl";

}
