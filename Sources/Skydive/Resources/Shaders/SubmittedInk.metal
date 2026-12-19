#include <metal_stdlib>
using namespace metal;

struct SubmittedInkOut {
    float4 position [[position]];
    float2 uv;
};

struct SubmittedInkUniforms {
    float time;          // 0 -> 1 dissolve & contraction progress
    float _pad0;         // explicit alignment padding for float2
    float2 center;       // normalized target focal point in the Blossom / pill header
    float rightExtent;   // normalized horizontal extent of the prompt text
    float sourceHeight;  // source prompt snapshot height (points)
    float headerHeight;  // target collapsed pill / blossom header height (points)
    float widthScale;    // horizontal contraction scale (1.0 -> compact pill)
    float3 layout;       // (viewportWidth, viewportHeight, cornerRadius)
};

vertex SubmittedInkOut submittedInkVertex(uint vid [[vertex_id]]) {
    constexpr float2 pos[4] = {
        float2(-1.0f, -1.0f),
        float2( 1.0f, -1.0f),
        float2(-1.0f,  1.0f),
        float2( 1.0f,  1.0f)
    };
    constexpr float2 uv[4] = {
        float2(0.0f, 1.0f),
        float2(1.0f, 1.0f),
        float2(0.0f, 0.0f),
        float2(1.0f, 0.0f)
    };
    SubmittedInkOut out;
    out.position = float4(pos[vid], 0.0f, 1.0f);
    out.uv = uv[vid];
    return out;
}

static inline float inkHash(float2 p) {
    float3 h = fract(float3(p.xyx) * float3(0.1031f, 0.1030f, 0.0973f));
    h += dot(h, h.yzx + 33.33f);
    return fract((h.x + h.y) * h.z);
}

static inline float inkNoise(float2 p) {
    float2 i = floor(p);
    float2 f = smoothstep(0.0f, 1.0f, fract(p));
    return mix(
        mix(inkHash(i), inkHash(i + float2(1.0f, 0.0f)), f.x),
        mix(inkHash(i + float2(0.0f, 1.0f)), inkHash(i + float2(1.0f, 1.0f)), f.x),
        f.y
    );
}

/// Fluid ink-dissolve & capillary cyan-cobalt contraction into the Blossom / pill header.
fragment half4 submittedInkFragment(
    SubmittedInkOut in [[stage_in]],
    constant SubmittedInkUniforms& u [[buffer(0)]],
    texture2d<half, access::sample> sourceTex [[texture(0)]]
) {
    constexpr sampler texSampler(address::clamp_to_zero, filter::linear);

    float t = saturate(u.time);
    if (t >= 0.999f) {
        return half4(0.0h);
    }

    float ease = t * t * (3.0f - 2.0f * t);
    float heightRatio = clamp(u.headerHeight / max(u.sourceHeight, 1.0f), 0.35f, 1.25f);

    // Contract UV coordinates smoothly toward the target header center & width scale.
    float2 rel = in.uv - u.center;
    float currentWidthScale = mix(1.0f, max(0.32f, u.widthScale), ease);
    float currentHeightScale = mix(1.0f, heightRatio, ease);
    float rightTaper = mix(1.0f, 1.0f + 0.25f * saturate(u.rightExtent), ease * saturate(in.uv.x));
    float2 contractedUV = u.center + float2(
        (rel.x / currentWidthScale) * rightTaper,
        rel.y / currentHeightScale
    );

    // Upward capillary drift + organic fluid turbulence peaking mid-flight.
    float bell = sin(t * M_PI_F);
    float2 aspect = float2(max(u.layout.x, 1.0f) / max(u.layout.y, 1.0f), 1.0f);
    float2 noiseCoord = in.uv * aspect * 7.5f + float2(t * 2.4f, -t * 3.1f);
    float n0 = inkNoise(noiseCoord) - 0.5f;
    float n1 = inkNoise(noiseCoord * 1.9f + float2(4.2f, 1.7f)) - 0.5f;

    float2 capillaryWarp = float2(
        n0 * 0.026f + (u.center.x - in.uv.x) * 0.14f * ease,
        (n1 * 0.045f - 0.065f * ease)
    ) * bell;

    float2 sampleUV = contractedUV - capillaryWarp;
    if (sampleUV.x < 0.0f || sampleUV.x > 1.0f || sampleUV.y < 0.0f || sampleUV.y > 1.0f) {
        return half4(0.0h);
    }

    // Traveling capillary wave front sweeping across the submitted prompt text.
    float sweepPos = mix(-0.18f, max(0.95f, u.rightExtent) + 0.22f, ease);
    float distFromFront = in.uv.x - sweepPos;
    float waveBand = exp(-42.0f * distFromFront * distFromFront);
    float dissolvedMask = smoothstep(-0.12f, 0.16f, sweepPos - in.uv.x + n0 * 0.10f);

    // Multi-tap silky capillary dispersion along the sweep front.
    float2 disperse = float2(0.008f, 0.014f) * (0.35f + 0.95f * waveBand) * bell;
    half4 s0 = sourceTex.sample(texSampler, sampleUV);
    half4 s1 = sourceTex.sample(texSampler, sampleUV + float2(disperse.x, -disperse.y * 0.5f));
    half4 s2 = sourceTex.sample(texSampler, sampleUV - float2(disperse.x * 0.7f, disperse.y));
    half4 baseSample = mix(s0, (s0 * 0.5h + s1 * 0.28h + s2 * 0.22h), half(saturate(waveBand + ease * 0.65f)));

    float glyphAlpha = float(baseSample.a);
    if (glyphAlpha <= 0.002f) {
        return half4(0.0h);
    }

    // Luminous icy-cyan & Skydive cobalt capillary tint along the dissolving ink edge.
    float3 icyCyan = float3(0.38f, 0.88f, 1.00f);
    float3 skydiveCobalt = float3(0.21f, 0.42f, 0.96f);
    float3 capillaryColor = mix(skydiveCobalt, icyCyan, saturate(waveBand * 0.85f + 0.25f * bell));

    float3 rgb = float3(baseSample.rgb) / max(glyphAlpha, 1e-4f);
    float tintMix = saturate(waveBand * 0.85f + ease * 0.55f);
    float3 litRGB = mix(rgb, capillaryColor, tintMix) + icyCyan * (waveBand * 0.48f * bell);

    // Smooth fade-out after the wave sweeps past each character.
    float fadeOut = (1.0f - smoothstep(0.55f, 1.0f, t)) * (1.0f - dissolvedMask * 0.72f * smoothstep(0.25f, 0.95f, t));
    float outAlpha = saturate(glyphAlpha * fadeOut + glyphAlpha * waveBand * 0.35f * (1.0f - t));

    return half4(half3(saturate(litRGB) * outAlpha), half(outAlpha));
}
