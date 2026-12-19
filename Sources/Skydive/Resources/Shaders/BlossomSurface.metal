#include <metal_stdlib>
using namespace metal;

struct BlossomUniforms {
    float2 viewportSize;
    float time;
    float voiceLevel;     // 0..1 active voice vibrancy
    float speechLevel;    // 0..1 live microphone RMS envelope
    float workingLevel;   // 0..1 active agent execution
    float orbProgress;    // 0 = capsule, 1 = 6-petal cloud blossom
    float breathPhase;
    float showsCenterMark;// >0.5 draws the rounded Skydive diving dart
    float spinAngle;      // continuous petal rotation driven by BlossomMotion.Activity
    float4 accentColor;   // Primary Skydive accent
};

struct BlossomOut {
    float4 position [[position]];
    float2 uv;
};

vertex BlossomOut blossomSurfaceVertex(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1u) & 2u, vid & 2u);
    BlossomOut out;
    out.position = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

static float2 rot2(float2 p, float a) {
    float c = cos(a);
    float s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

static float smin(float a, float b, float k) {
    float h = saturate(0.5f + 0.5f * (b - a) / max(k, 1e-4f));
    return mix(b, a, h) - k * h * (1.0f - h);
}

// 6-petal billowing cloud-flower blossom SDF with large smooth union matching Skydive.app
static float sdBlossom(float2 p, float R, float angle, float speech, float breath) {
    float2 q = rot2(p, angle);
    float centerR = R * (0.54f + 0.015f * sin(breath));
    float d = length(q) - centerR;

    const int PETALS = 6;
    float ringR = R * (0.535f + 0.020f * speech);
    float lobeBaseR = R * 0.365f;
    float smoothK = R * 0.240f;

    for (int i = 0; i < PETALS; ++i) {
        float theta = (float(i) / float(PETALS)) * 6.2831853f - 1.5707963f;
        float wobble = 1.0f + 0.024f * sin(breath * 1.15f + float(i) * 1.9f) * (0.25f + 0.75f * speech);
        float2 c = float2(cos(theta), sin(theta)) * (ringR * wobble);
        float lobeR = lobeBaseR * (0.985f + 0.025f * cos(breath * 0.9f - float(i) * 1.4f));
        d = smin(d, length(q - c) - lobeR, smoothK);
    }
    return d;
}

static float sdCapsule(float2 p, float2 halfSize) {
    float r = min(halfSize.x, halfSize.y);
    float2 spine = max(halfSize - float2(r), float2(0.0f));
    float2 q = p - clamp(p, -spine, spine);
    return length(q) - r;
}

static float sdShape(float2 p, float2 halfSize, float R, float angle, float speech, float breath, float orb) {
    float b = sdBlossom(p, R, angle, speech, breath);
    if (orb > 0.995f) return b;
    float c = sdCapsule(p, halfSize);
    if (orb < 0.005f) return c;
    return mix(c, b, smoothstep(0.0f, 1.0f, orb));
}

// Smooth rounded equilateral triangle dart
static float sdRoundedTriangle(float2 p, float2 a, float2 b, float2 c, float radius) {
    float2 e0 = b - a, e1 = c - b, e2 = a - c;
    float2 v0 = p - a, v1 = p - b, v2 = p - c;
    float2 pq0 = v0 - e0 * saturate(dot(v0, e0) / max(dot(e0, e0), 1e-6f));
    float2 pq1 = v1 - e1 * saturate(dot(v1, e1) / max(dot(e1, e1), 1e-6f));
    float2 pq2 = v2 - e2 * saturate(dot(v2, e2) / max(dot(e2, e2), 1e-6f));
    float s = sign(e0.x * e2.y - e0.y * e2.x);
    float2 d = min(min(float2(dot(pq0, pq0), s * (v0.x * e0.y - v0.y * e0.x)),
                       float2(dot(pq1, pq1), s * (v1.x * e1.y - v1.y * e1.x))),
                       float2(dot(pq2, pq2), s * (v2.x * e2.y - v2.y * e2.x)));
    return -sqrt(d.x) * sign(d.y) - radius;
}

static float sdSkydiveMark(float2 p, float R) {
    float2 q = p / max(R, 1.0f);
    // Bold soft-cornered diving dart matching welcome_2.png (+y is downward in Metal UV space)
    float2 topLeft = float2(-0.172f, -0.195f);
    float2 rightTip = float2(0.238f, -0.018f);
    float2 bottomLeft = float2(-0.052f, 0.225f);
    return sdRoundedTriangle(q, topLeft, rightTip, bottomLeft, 0.062f) * R;
}

fragment half4 blossomSurfaceFragment(BlossomOut in [[stage_in]],
                                      constant BlossomUniforms& u [[buffer(0)]]) {
    float2 size = max(u.viewportSize, float2(1.0f));
    float2 p = (in.uv - 0.5f) * size;
    float shortR = 0.5f * min(size.x, size.y);
    float blossomR = shortR * 0.94f;
    float2 capHalf = 0.5f * size - float2(2.0f);

    float active = max(u.voiceLevel, u.workingLevel);
    float spin = u.spinAngle;

    float sdf = sdShape(p, capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress);
    float aa = max(0.38f, min(1.0f, fwidth(sdf) * 0.95f));
    float mask = 1.0f - smoothstep(-aa, aa, sdf);
    if (mask <= 0.001f) {
        return half4(0.0h);
    }

    // Smooth pillowy surface gradient for 3D refractive bevel across the cloud lobes
    float eps = max(0.65f, shortR * 0.016f);
    float gx = sdShape(p + float2(eps, 0.0f), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress)
             - sdShape(p - float2(eps, 0.0f), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress);
    float gy = sdShape(p + float2(0.0f, eps), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress)
             - sdShape(p - float2(0.0f, eps), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress);
    float2 grad = float2(gx, gy);
    grad /= max(length(grad), 1e-4f);

    // Narrow perimeter band so ONLY the outer cloud contour gets icy frost (eliminates 6 internal lobe dots)
    float radial = saturate(1.0f + sdf / max(blossomR * 0.34f, 1.0f));
    float centerDist = saturate(length(p) / max(blossomR * 0.92f, 1.0f));
    float bevelCurve = pow(radial, 1.85f);
    float3 n = normalize(float3(grad * bevelCurve * 0.80f, sqrt(max(0.10f, 1.0f - 0.64f * bevelCurve * bevelCurve))));
    float fresnel = pow(saturate(1.0f - n.z), 1.75f);

    // Subtle Snell refraction through the icy-cyan liquid crystal cloud
    float3 view = float3(0.0f, 0.0f, 1.0f);
    float3 refr = refract(-view, n, 1.0f / 1.45f);
    float2 nCoord = p / max(blossomR, 1.0f) + refr.xy * 0.10f;

    // Smooth continuous fluid glow across the whole interior (matching welcome_2.png)
    float phase = u.time * (0.75f + 1.35f * u.speechLevel + 0.65f * u.workingLevel);
    float2 upper = nCoord - float2(-0.14f, -0.24f);
    float2 lower = nCoord - float2(0.14f, 0.26f);

    float swirlStrength = 0.34f + 0.48f * active;
    float s1 = sin(phase * 0.85f), c1 = cos(phase * 0.85f);
    float s2 = sin(phase * 0.62f), c2 = cos(phase * 0.62f);
    upper -= swirlStrength * float2(0.15f * s1, 0.10f * (1.0f - c1));
    lower -= swirlStrength * float2(0.12f * (1.0f - c2), 0.15f * s2);
    upper = rot2(upper, 0.72f * swirlStrength * s1 * saturate(1.0f - dot(upper, upper)));
    lower = rot2(lower, -0.85f * swirlStrength * s2 * saturate(1.0f - dot(lower, lower)));

    float cyanGlow = exp2(-1.45f * dot(upper * float2(1.02f, 1.08f), upper * float2(1.02f, 1.08f)));
    float azurePool = exp2(-1.60f * dot(lower * float2(1.08f, 1.04f), lower * float2(1.08f, 1.04f)));

    // Rich luminous sky-cyan / cobalt core palette matching welcome_2.png & welcome_extra_2.png
    float3 brightTurquoise = float3(0.36f, 0.84f, 1.00f);
    float3 skyCyan = float3(0.16f, 0.65f, 0.99f);
    float3 electricAzure = float3(0.09f, 0.45f, 0.95f);
    float3 deepSkyBlue = float3(0.06f, 0.31f, 0.86f);

    float3 activePigment = mix(skyCyan, brightTurquoise, saturate(cyanGlow * (0.78f + 0.22f * u.speechLevel)));
    activePigment = mix(activePigment, electricAzure, saturate(0.22f + 0.42f * (1.0f - cyanGlow)));
    activePigment = mix(activePigment, deepSkyBlue, saturate(azurePool * 0.68f));

    // Keep idle blossom deeply saturated sky-cyan & cobalt rather than pale milky-white
    float3 idleGlass = mix(float3(0.26f, 0.74f, 0.99f), float3(0.08f, 0.38f, 0.90f), saturate(0.24f + azurePool * 0.74f));
    float3 transmitted = mix(idleGlass, activePigment, mix(0.86f, 1.0f, saturate(active)));

    // Tight narrow frosted icy-white outer rim glow (starts around 0.58-0.96 radial, preserving rich blue core)
    float frost = smoothstep(0.58f, 0.96f, radial) * smoothstep(0.46f, 0.88f, centerDist);
    float rimGlow = smoothstep(0.72f, 0.98f, radial);
    float3 frostedIce = mix(float3(0.78f, 0.94f, 1.00f), float3(0.96f, 0.995f, 1.00f),
                            smoothstep(-0.75f, 0.75f, -nCoord.y * 0.8f - nCoord.x * 0.4f));
    float3 color = mix(transmitted, frostedIce, frost * 0.64f);

    // Soft directional upper-left sky highlight & crisp narrow Fresnel cloud sheen
    float bevelLight = saturate(dot(n.xy, normalize(float2(-0.52f, -0.85f))));
    float rimGlint = pow(bevelLight, 2.6f) * smoothstep(0.58f, 0.96f, radial);
    color = mix(color, float3(0.97f, 0.995f, 1.00f), saturate(0.32f * rimGlow + 0.34f * fresnel * smoothstep(0.45f, 0.96f, radial)));
    color += float3(0.96f, 0.995f, 1.00f) * (rimGlint * (0.34f + 0.22f * u.speechLevel) + fresnel * 0.08f * smoothstep(0.45f, 0.96f, radial));

    // Bold recessed centered dark-navy diving dart for crisp figure-ground contrast
    if (u.showsCenterMark > 0.5f && u.orbProgress > 0.45f) {
        float markD = sdSkydiveMark(p, blossomR);
        float markAA = max(0.45f, min(1.0f, fwidth(markD) * 0.9f));
        float markMask = 1.0f - smoothstep(-markAA, markAA, markD);

        // Subtle inner recess bevel on the dart
        float bevelFade = saturate(-markD / max(blossomR * 0.06f, 1.0f));
        float3 dartCore = float3(0.03f, 0.10f, 0.26f);
        float3 dartEdge = float3(0.07f, 0.20f, 0.43f);
        float3 markColor = mix(dartEdge, dartCore, bevelFade);

        // Subtle upper-left cyan inner bevel highlight along the recessed edge
        float markRim = smoothstep(-markAA * 3.0f, 0.0f, markD) * markMask;
        markColor += float3(0.24f, 0.58f, 0.92f) * markRim * 0.25f;

        float markAlpha = mix(0.95f, 0.82f, smoothstep(0.0f, 1.0f, u.workingLevel))
                        * smoothstep(0.45f, 0.85f, u.orbProgress);
        color = mix(color, markColor, markMask * markAlpha);
    }

    float alpha = mix(0.90f, 0.97f, saturate(active + frost * 0.48f)) * mask;
    return half4(half3(saturate(color) * alpha), half(alpha));
}
