#include <metal_stdlib>
using namespace metal;

struct BlossomUniforms {
    float2 viewportSize;
    float time;
    float voiceLevel;     // 0..1 active voice mode blend
    float speechLevel;    // 0..1 live microphone RMS envelope
    float workingLevel;   // 0..1 active agent execution blend
    float orbProgress;    // 0 = capsule bar, 1 = circular orb
    float breathPhase;
    float4 accentColor;   // Primary iris tint (Skydive cobalt blue by default)
};

struct BlossomOut {
    float4 position [[position]];
    float2 uv;
};

vertex BlossomOut blossomSurfaceVertex(uint vid [[vertex_id]]) {
    // Fullscreen triangle covering clip space cleanly
    float2 uv = float2((vid << 1u) & 2u, vid & 2u);
    BlossomOut out;
    out.position = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

static float2 rotate2D(float2 p, float angle) {
    float c = cos(angle);
    float s = sin(angle);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

static float sdCapsuleOrCircle(float2 p, float2 halfSize, float orbProgress) {
    float r = min(halfSize.x, halfSize.y);
    float2 spine = max(halfSize - float2(r), float2(0.0f)) * (1.0f - orbProgress);
    float2 q = p - clamp(p, -spine, spine);
    return length(q) - r;
}

fragment half4 blossomSurfaceFragment(BlossomOut in [[stage_in]],
                                      constant BlossomUniforms& u [[buffer(0)]]) {
    float2 size = max(u.viewportSize, float2(1.0f));
    float2 p = (in.uv - 0.5f) * size;
    float shortRadius = 0.5f * min(size.x, size.y);
    float breath = 1.0f + 0.025f * sin(u.breathPhase) * (0.4f + 0.6f * u.speechLevel);
    float2 halfSize = (0.5f * size - float2(1.5f)) * mix(1.0f, breath, u.orbProgress);

    float sdf = sdCapsuleOrCircle(p, halfSize, u.orbProgress);
    float aa = max(1.0f, fwidth(sdf));
    float mask = 1.0f - smoothstep(-aa, aa, sdf);
    if (mask <= 0.001f) {
        return half4(0.0h);
    }

    // Normalized radial depth from center (0) to rim (1)
    float radial = saturate(1.0f + sdf / max(1.0f, shortRadius));
    float2 nCoord = p / max(shortRadius, 1.0f);

    // Fluid pigment pools that swirl smoothly when speaking or working
    float activity = max(u.voiceLevel, u.workingLevel * 0.85f);
    float speed = 0.65f + 1.6f * u.speechLevel + 0.8f * u.workingLevel;
    float phase = u.time * speed;

    float2 upper = nCoord - float2(0.14f, -0.34f);
    float2 lower = nCoord - float2(-0.12f, 0.30f);

    if (activity > 0.01f) {
        float s1 = sin(phase * 0.95f);
        float c1 = cos(phase * 0.95f);
        float s2 = sin(phase * 0.72f);
        float c2 = cos(phase * 0.72f);

        upper -= activity * float2(0.22f * s1, 0.14f * (1.0f - c1));
        lower -= activity * float2(0.16f * (1.0f - c2), 0.19f * s2);

        upper = rotate2D(upper, 1.05f * activity * s1 * saturate(1.0f - dot(upper, upper)));
        lower = rotate2D(lower, -1.25f * activity * s2 * saturate(1.0f - dot(lower, lower)));
    }

    float upperGlow = exp2(-2.2f * dot(upper * float2(1.15f, 1.5f), upper * float2(1.15f, 1.5f)));
    float lowerDepth = exp2(-2.0f * dot(lower * float2(1.45f, 1.38f), lower * float2(1.45f, 1.38f)));

    // Base glass & iridescent cobalt/violet pigment transmission
    float3 cobalt = u.accentColor.rgb;
    float3 skyCyan = float3(0.42f, 0.76f, 1.0f);
    float3 deepIndigo = float3(0.16f, 0.24f, 0.72f);
    float3 graphite = mix(float3(0.28f, 0.31f, 0.36f), float3(0.68f, 0.72f, 0.78f), upperGlow);

    float3 activePigment = mix(cobalt, skyCyan, saturate(upperGlow * (0.65f + 0.35f * u.speechLevel)));
    activePigment = mix(activePigment, deepIndigo, saturate(lowerDepth * 0.65f));
    float3 transmitted = mix(graphite, activePigment, saturate(activity));

    // Frosted glass rim & top-left specular shoulder
    float frost = smoothstep(0.62f, 0.98f, radial);
    float rimLip = smoothstep(0.86f, 0.98f, radial);
    float3 shoulder = float3(0.88f, 0.92f, 0.98f);
    float3 color = mix(transmitted, shoulder, frost * 0.52f);

    float2 specDir = normalize(float2(-0.55f, -0.83f));
    float bevelSpec = saturate(dot(normalize(nCoord + 1e-4f), specDir));
    float glint = pow(bevelSpec, 5.0f) * smoothstep(0.65f, 0.95f, radial) * (0.45f + 0.55f * u.speechLevel);
    color += float3(1.0f) * glint * 0.55f;
    color += float3(0.95f, 0.97f, 1.0f) * rimLip * 0.14f;

    float alpha = mix(0.76f, 0.90f, activity) * mask;
    return half4(half3(saturate(color) * alpha), half(alpha));
}
