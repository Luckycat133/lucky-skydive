#include <metal_stdlib>
using namespace metal;

struct BlossomUniforms {
    float2 viewportSize;
    float time;
    float voiceLevel;     // 0..1 active voice / cobalt vibrancy
    float speechLevel;    // 0..1 live microphone RMS envelope
    float workingLevel;   // 0..1 active agent execution (ghosts center mark)
    float orbProgress;    // 0 = capsule, 1 = 7-petal scalloped blossom
    float breathPhase;
    float showsCenterMark;// >0.5 draws the rounded Skydive arrow mark
    float4 accentColor;   // Primary Skydive cobalt RGB(53,102,240)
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

// 7-petal pillowy organic cloud-flower blossom SDF matching Skydive's iconic silhouette
static float sdBlossom(float2 p, float R, float angle, float speech, float breath) {
    float2 q = rot2(p, angle);
    float centerR = R * (0.49f + 0.018f * sin(breath));
    float d = length(q) - centerR;

    const int PETALS = 7;
    float ringR = R * (0.505f + 0.022f * speech);
    float lobeBaseR = R * 0.300f;
    float smoothK = R * 0.050f;

    for (int i = 0; i < PETALS; ++i) {
        float theta = (float(i) / float(PETALS)) * 6.2831853f;
        float wobble = 1.0f + 0.032f * sin(breath * 1.15f + float(i) * 1.9f) * (0.35f + 0.65f * speech);
        float2 c = float2(cos(theta), sin(theta)) * (ringR * wobble);
        float lobeR = lobeBaseR * (0.98f + 0.035f * cos(breath * 0.9f - float(i) * 1.4f));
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

// Smooth rounded triangle pointer arrow matching SkydiveMark.svg center cutout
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
    // Normalize to [-1, 1] and place a crisp sculpted rounded cursor dart inside the blossom
    float2 q = p / max(R, 1.0f);
    // Vertices matching Skydive's rounded cursor dart inside the blossom
    float2 tip = float2(-0.15f, -0.19f);
    float2 bottom = float2(-0.02f, 0.23f);
    float2 right = float2(0.23f, -0.02f);
    return sdRoundedTriangle(q, tip, bottom, right, 0.048f) * R;
}

fragment half4 blossomSurfaceFragment(BlossomOut in [[stage_in]],
                                      constant BlossomUniforms& u [[buffer(0)]]) {
    float2 size = max(u.viewportSize, float2(1.0f));
    float2 p = (in.uv - 0.5f) * size;
    float shortR = 0.5f * min(size.x, size.y);
    float blossomR = shortR * 0.92f;
    float2 capHalf = 0.5f * size - float2(2.0f);

    float active = max(u.voiceLevel, u.workingLevel);
    float spin = u.time * (0.18f + 0.55f * u.workingLevel + 0.35f * u.speechLevel);

    float sdf = sdShape(p, capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress);
    float aa = max(0.55f, min(1.25f, fwidth(sdf) * 0.85f));
    float mask = 1.0f - smoothstep(-aa, aa, sdf);
    if (mask <= 0.001f) {
        return half4(0.0h);
    }

    // Estimate analytic surface gradient for 3D pillowy bevel normal on every petal lobe
    float eps = max(0.65f, shortR * 0.014f);
    float gx = sdShape(p + float2(eps, 0.0f), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress)
             - sdShape(p - float2(eps, 0.0f), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress);
    float gy = sdShape(p + float2(0.0f, eps), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress)
             - sdShape(p - float2(0.0f, eps), capHalf, blossomR, spin, u.speechLevel, u.breathPhase, u.orbProgress);
    float2 grad = float2(gx, gy);
    float gLen = max(length(grad), 1e-4f);
    grad /= gLen;

    // Radial rim depth (0 in interior center, 1 at scalloped petal edge)
    float radial = saturate(1.0f + sdf / max(blossomR * 0.60f, 1.0f));
    float bevelCurve = pow(radial, 2.35f);
    float3 n = normalize(float3(grad * bevelCurve * 0.90f, sqrt(max(0.06f, 1.0f - 0.78f * bevelCurve * bevelCurve))));
    float fresnel = pow(saturate(1.0f - n.z), 2.1f);

    // Snell refraction (IOR 1.47) through the curved liquid-glass blossom lens
    float3 view = float3(0.0f, 0.0f, 1.0f);
    float3 refr = refract(-view, n, 1.0f / 1.47f);
    float2 nCoord = p / max(blossomR, 1.0f) + refr.xy * 0.14f;

    // Dual swirling translucent pigment currents (upper cyan sky pool + lower deep royal cobalt pool)
    float phase = u.time * (0.85f + 1.45f * u.speechLevel + 0.70f * u.workingLevel);
    float2 upper = nCoord - float2(0.14f, -0.36f);
    float2 lower = nCoord - float2(-0.12f, 0.34f);

    float swirlStrength = 0.45f + 0.55f * active;
    float s1 = sin(phase * 0.92f), c1 = cos(phase * 0.92f);
    float s2 = sin(phase * 0.68f), c2 = cos(phase * 0.68f);
    upper -= swirlStrength * float2(0.22f * s1, 0.14f * (1.0f - c1));
    lower -= swirlStrength * float2(0.16f * (1.0f - c2), 0.20f * s2);
    upper = rot2(upper, 0.95f * swirlStrength * s1 * saturate(1.0f - dot(upper, upper)));
    lower = rot2(lower, -1.15f * swirlStrength * s2 * saturate(1.0f - dot(lower, lower)));

    float skyGlow = exp2(-2.3f * dot(upper * float2(1.1f, 1.35f), upper * float2(1.1f, 1.35f)));
    float cobaltDepth = exp2(-2.2f * dot(lower * float2(1.30f, 1.20f), lower * float2(1.30f, 1.20f)));

    // Palette matching Skydive's authentic glowing azure/sky-cyan/cobalt glass blossom
    float3 skyCyan = float3(0.42f, 0.86f, 1.0f);
    float3 azure = float3(0.14f, 0.50f, 0.98f);
    float3 royalBlue = u.accentColor.rgb;
    float3 deepCobalt = float3(0.04f, 0.14f, 0.66f);

    float3 activePigment = mix(azure, skyCyan, saturate(skyGlow * (0.76f + 0.24f * u.speechLevel)));
    activePigment = mix(activePigment, royalBlue, saturate(0.32f + 0.40f * (1.0f - skyGlow)));
    activePigment = mix(activePigment, deepCobalt, saturate(cobaltDepth * 0.84f));

    // Even in calm idle orb mode, keep a crisp translucent azure/cobalt pool contrast
    float3 idleGlass = mix(float3(0.66f, 0.79f, 0.97f), float3(0.22f, 0.40f, 0.78f), cobaltDepth);
    float colorBlend = mix(0.72f, 1.0f, saturate(active));
    float3 transmitted = mix(idleGlass, activePigment, colorBlend);

    // Translucent frosted ice-white scalloped shoulder & crisp Fresnel rim specular
    float frost = smoothstep(0.60f, 0.98f, radial);
    float innerRim = smoothstep(0.76f, 0.91f, radial) * (1.0f - smoothstep(0.91f, 0.995f, radial));
    float outerLip = smoothstep(0.92f, 0.995f, radial);

    float3 frostedShoulder = mix(float3(0.76f, 0.90f, 1.0f), float3(0.97f, 0.99f, 1.0f), smoothstep(-0.6f, 0.6f, -nCoord.y));
    float3 color = mix(transmitted, frostedShoulder, frost * 0.66f);

    // Top-left sky reflection + directional petal caustic glints + scalloped Fresnel rim
    float bevelLight = saturate(dot(n.xy, normalize(float2(-0.48f, -0.88f))));
    float rimGlint = pow(bevelLight, 3.8f) * smoothstep(0.58f, 0.96f, radial);
    color = mix(color, float3(0.96f, 0.99f, 1.0f), saturate(0.36f * innerRim + 0.42f * fresnel * radial));
    color += float3(1.0f) * (rimGlint * (0.48f + 0.32f * u.speechLevel) + fresnel * 0.16f);
    color -= outerLip * float3(0.07f, 0.04f, 0.01f);

    // Centered dark-cobalt Skydive rounded pointer-arrow mark (ghosts out when working)
    if (u.showsCenterMark > 0.5f && u.orbProgress > 0.45f) {
        float markD = sdSkydiveMark(p, blossomR);
        float markAA = max(0.55f, min(1.1f, fwidth(markD) * 0.8f));
        float markMask = 1.0f - smoothstep(-markAA, markAA, markD);
        float markRim = smoothstep(-markAA * 2.5f, 0.0f, markD) * markMask;
        float markAlpha = mix(0.94f, 0.30f, smoothstep(0.0f, 1.0f, u.workingLevel)) * smoothstep(0.45f, 0.85f, u.orbProgress);
        float3 markColor = mix(float3(0.03f, 0.11f, 0.30f), float3(0.10f, 0.30f, 0.64f), u.workingLevel);
        markColor += float3(0.22f, 0.44f, 0.85f) * markRim * 0.32f * (1.0f - u.workingLevel);
        color = mix(color, markColor, markMask * markAlpha);
    }

    float alpha = mix(0.88f, 0.96f, saturate(active + frost * 0.45f)) * mask;
    return half4(half3(saturate(color) * alpha), half(alpha));
}
