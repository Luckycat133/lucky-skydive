#include <metal_stdlib>
using namespace metal;

struct ParachuteFlight {
    float time;
    float wind;
    float lift;
    float inflation;
};

struct ParachuteVertex {
    float4 clip [[position]];
    float3 normal;
    float2 uv;
    int cell [[flat]];
};

static float2 turn2(float2 p, float a) {
    return float2(cos(a) * p.x - sin(a) * p.y, sin(a) * p.x + cos(a) * p.y);
}

// 7-cell ram-air parachute wing geometry with rib curvature, trailing edge flutter, and gust banking
static float3 canopyWing(float s, float a, ParachuteFlight f) {
    float u = 2.0f * s / 7.0f - 1.0f;
    float rib = sin(M_PI_F * fract(s));
    float tip = saturate((abs(u) - 0.89f) / 0.11f);
    float cap = sqrt(max(0.0f, 1.0f - tip * tip));
    float arch = u * (0.93f + 0.10f * (1.0f - f.inflation));
    float ca = cos(a), sa = sin(a);
    float chord = (46.0f - 7.0f * u * u + 2.8f * rib) * ca;
    float thickness = (11.8f + 4.3f * rib) * (1.0f + 0.38f * ca) * sa;
    float camber = 4.0f * sa * sa;

    float ripple = 0.45f * sin(7.0f * f.time - 5.0f * u + ca) + 0.17f * sin(12.7f * f.time + 9.0f * u);
    float settled = smoothstep(0.75f, 1.28f, f.time) * smoothstep(0.5f, 0.93f, f.lift);
    float trailing = smoothstep(-0.15f, 1.0f, -ca);
    ripple *= mix(1.0f, 0.30f * trailing, settled);

    float twist = u * f.wind * 0.15f + 0.04f * ripple;
    float2 profile = turn2(cap * float2(chord, thickness + camber), twist);
    float h = profile.y + (1.0f - ca) * cap * ripple * 1.65f;
    float3 p = float3((126.0f + h) * sin(arch), (126.0f + h) * cos(arch) - 126.0f, profile.x - 6.0f * u * u);

    p.zy = turn2(p.zy, -0.37f - 0.12f * f.wind);
    p.xz = turn2(p.xz, -0.22f + 0.47f * f.wind);
    p.xy = turn2(p.xy, 0.085f * f.wind);

    float spread = 0.06f * f.lift + 0.94f * f.inflation;
    return p * float3(spread, f.lift, spread);
}

static float3 projectCanopy(float3 p, ParachuteFlight f) {
    p.xy *= 490.0f / max(1.0f, 490.0f - p.z);
    p.y += 34.0f + 132.0f * f.lift;
    return p;
}

vertex ParachuteVertex parachuteWingVertex(uint i [[vertex_id]],
                                           uint strip [[instance_id]],
                                           constant ParachuteFlight& f [[buffer(0)]]) {
    ParachuteVertex v = {};
    float3 pos;
    float t = float(i / 2) / 72.0f;

    if (strip < 12) {
        bool rear = strip >= 8;
        float s = rear ? (1.0f + float(strip - 8) * 5.0f / 3.0f) : clamp(float(strip), 0.22f, 6.78f);
        float3 attach = projectCanopy(canopyWing(s, rear ? -2.35f : -0.92f, f), f);
        float3 bridle = float3(s < 3.5f ? -31.0f : 31.0f, 33.0f, 0.0f);
        pos = mix(bridle, attach, t);
        pos.x += sin(t * M_PI_F) * f.wind * (rear ? 3.5f : 2.0f);
        float2 delta = attach.xy - bridle.xy;
        pos.xy += normalize(float2(delta.y, -delta.x)) * ((i % 2) ? 0.55f : -0.55f);
        v.cell = rear ? -2 : -1;
    } else {
        uint wingStrip = strip - 12;
        v.cell = int(wingStrip / 20);
        float s = float(wingStrip + (i % 2)) / 20.0f;
        float a = (2.0f * t - 1.0f) * M_PI_F;
        pos = projectCanopy(canopyWing(s, a, f), f);
        float q = clamp(s, 0.001f, 6.999f);
        float3 span = canopyWing(q + 0.001f, a, f) - canopyWing(q - 0.001f, a, f);
        float3 chord = canopyWing(q, a + 0.004f, f) - canopyWing(q, a - 0.004f, f);
        v.normal = normalize(cross(span, chord));
        v.uv = float2(s - float(v.cell), a);
    }

    v.clip = float4(pos.x / 160.0f, pos.y / 112.0f - 1.0f, 0.5f - pos.z / 320.0f, 1.0f);
    return v;
}

fragment half4 parachuteWingFragment(ParachuteVertex v [[stage_in]]) {
    if (v.cell < 0) {
        half alpha = v.cell == -2 ? 0.36h : 0.72h;
        return half4(alpha, alpha, alpha, alpha);
    }
    float u = v.uv.x;
    float a = v.uv.y;
    bool gold = (v.cell % 2) != 0;
    float3 base = gold ? float3(1.0f, 0.79f, 0.16f) : float3(0.97f, 0.23f, 0.10f);
    float3 n = normalize(v.normal);
    float3 light = normalize(float3(-0.45f, 0.74f, 0.51f));
    float diffuse = dot(n, light);
    float silk = pow(max(0.0f, dot(n, normalize(light + float3(0.0f, 0.0f, 1.0f)))), 16.0f);
    float seam = exp(-40.0f * min(u, 1.0f - u));
    float3 color = base * (0.80f + 0.30f * diffuse - 0.11f * seam);
    color += silk * float3(0.28f, 0.24f, 0.19f);

    float intake = length(float2((u - 0.5f) / 0.46f, (a + 0.22f) / 0.49f));
    float3 inside = base * (0.42f - 0.25f * a) * float3(1.0f, 0.78f, 0.64f);
    color = mix(inside, color, smoothstep(0.94f, 1.02f, intake));
    color += 0.09f * exp(-16.0f * abs(intake - 1.04f));
    return half4(half3(saturate(color)), 1.0h);
}
