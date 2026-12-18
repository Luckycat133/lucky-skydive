#include <metal_stdlib>
using namespace metal;

struct MotionBlurVertexOut {
    float4 position [[position]];
    float2 uv;
};

struct MotionBlurUniforms {
    float2 velocity;      // normalized UV displacement across shutter interval
    float shutter;        // 0..1 shutter opening strength
    float fadeEdges;      // soft alpha vignette along blur streak
};

vertex MotionBlurVertexOut dockMotionBlurVertex(uint vid [[vertex_id]]) {
    constexpr float2 pos[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    constexpr float2 uv[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    MotionBlurVertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = uv[vid];
    return out;
}

/// 21-tap directional Gaussian-weighted shutter motion blur for Dock & launch animations.
fragment float4 dockMotionBlurFragment(
    MotionBlurVertexOut in [[stage_in]],
    constant MotionBlurUniforms &u [[buffer(0)]],
    texture2d<float> sourceTex [[texture(0)]]
) {
    constexpr sampler texSampler(address::clamp_to_zero, filter::linear);

    float speed = length(u.velocity) * saturate(u.shutter);
    if (speed < 0.0005) {
        return sourceTex.sample(texSampler, in.uv);
    }

    float2 stepVec = u.velocity * saturate(u.shutter);
    float4 accum = float4(0.0);
    float weightSum = 0.0;

    // 21 symmetric taps (-10 ... +10)
    for (int i = -10; i <= 10; ++i) {
        float t = float(i) / 10.0;
        float w = exp(-2.2 * t * t);
        float2 sampleUV = in.uv + stepVec * (t * 0.5);
        float4 s = sourceTex.sample(texSampler, sampleUV);
        accum += s * w;
        weightSum += w;
    }

    float4 color = accum / max(weightSum, 0.0001);
    if (u.fadeEdges > 0.0) {
        float2 edge = smoothstep(float2(0.0), float2(0.04 * u.fadeEdges), in.uv)
                    * smoothstep(float2(0.0), float2(0.04 * u.fadeEdges), 1.0 - in.uv);
        color *= edge.x * edge.y;
    }
    return color;
}
