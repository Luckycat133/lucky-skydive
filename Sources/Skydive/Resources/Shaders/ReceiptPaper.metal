#include <metal_stdlib>
using namespace metal;

struct ReceiptVertex {
    float4 clip [[position]];
    float3 worldPos;
    float2 paperUV;
    float3 normal;
    float crease;
};

static inline float receiptHash(float2 p) {
    float3 h = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    h += dot(h, h.yzx + 33.33);
    return fract((h.x + h.y) * h.z);
}

static inline float receiptNoise(float2 p) {
    float2 base = floor(p);
    float2 t = smoothstep(0.0, 1.0, fract(p));
    return mix(
        mix(receiptHash(base), receiptHash(base + float2(1.0, 0.0)), t.x),
        mix(receiptHash(base + float2(0.0, 1.0)), receiptHash(base + float2(1.0, 1.0)), t.x),
        t.y
    ) - 0.5;
}

static inline float2 rotatePaper(float2 p) {
    return float2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y);
}

static inline float paperFacets(float2 p) {
    float2 cell = floor(p);
    float2 t = fract(p);
    float2 side = t.x > t.y ? float2(1.0, 0.0) : float2(0.0, 1.0);
    return receiptHash(cell) * (1.0 - max(t.x, t.y))
         + receiptHash(cell + side) * abs(t.x - t.y)
         + receiptHash(cell + 1.0) * min(t.x, t.y) - 0.5;
}

static inline float paperWrinkles(float2 p) {
    float2 q = p + 12.0 * float2(receiptNoise(rotatePaper(p) / 56.0), receiptNoise(p / 42.0 + 7.5));
    float a = paperFacets(rotatePaper(q) / 31.0);
    float b = paperFacets(q / 19.0);
    float ridge = a + 0.20 * b;
    return 2.35 * a + 1.10 * b + 0.18 * receiptNoise(rotatePaper(q) / 7.0) - 0.52 * exp(-360.0 * ridge * ridge);
}

static inline float creaseWave(float phase) {
    return asin(0.992 * sin(phase)) * (2.0 / M_PI_F);
}

static inline float creasePhaseAt(float2 uv, float4 p) {
    float u = uv.x / max(1.0, p.x * 0.5);
    float v = uv.y - p.y;
    return v * 0.072 + 0.48 * sin(v / 47.0) + u * 2.25 * sin(v / 69.0 + 1.0)
         + 2.0 * receiptNoise(uv / 90.0) + 0.78 * paperFacets(rotatePaper(uv) / 51.0);
}

static inline float gatheredLen(float y, float span) {
    float t = saturate(y / max(1.0, span));
    return span * t * t * t * (1.0 - 0.5 * t) + max(0.0, y - span);
}

static inline float softPositive(float d) {
    float c = max(0.0, 64.0 - abs(d));
    return max(d, 0.0) + (c * c) / 256.0;
}

/// Evaluates 3D folded sheet coordinates:
/// p = (paperWidth, paperHeight, foldAmount, foldSpan)
static inline float4 evalReceiptSheet(float2 uv, float4 p) {
    float d = uv.y - (p.y - p.z);
    if (d < -64.0 || p.z <= 0.001) {
        return float4(uv, 0.0, 0.0);
    }
    float progress = uv.y - (p.y - p.w);
    float span = max(1.0, p.w * 0.89);
    float tension = smoothstep(0.0, 100.0, p.z);
    float gather = smoothstep(-64.0, 64.0, d) * tension * smoothstep(0.0, span, progress);
    float u = uv.x / max(1.0, p.x * 0.5);
    float phase = creasePhaseAt(uv, p);
    float fold = creaseWave(phase);
    float peak = creaseWave(phase - 1.58);
    float bend = paperFacets(rotatePaper(uv) / 39.0);

    float x = uv.x + gather * (3.0 * fold - 6.8 * u + 5.8 * bend);
    float extra = softPositive(d) - softPositive(uv.y - p.y);
    float compressed = gatheredLen(progress, span) - gatheredLen(progress - extra, span);
    float y = uv.y - 0.54 * compressed + gather * (12.5 * fold + 7.5 * bend);
    float z = gather * (17.5 + 10.5 * peak + 16.5 * bend + 4.8 * paperFacets(uv / 21.0));
    return float4(x, y, z, gather);
}

vertex ReceiptVertex receiptPaperVertex(
    uint id [[vertex_id]],
    uint row [[instance_id]],
    constant float4 &p [[buffer(0)]],
    constant float2 &viewport [[buffer(1)]]
) {
    // 64 columns -> 130 vertices per triangle strip row, 128 rows
    float2 cell = float2(float(id / 2), float(row + (id % 2)));
    float startY = max(0.0, p.y - p.w - 64.0);
    float y = cell.y == 0.0 ? 0.0 : mix(startY, p.y, (cell.y - 1.0) / 127.0);
    float2 uv = float2((cell.x / 32.0 - 1.0) * (p.x * 0.5 - 2.0), y);

    float4 pt = evalReceiptSheet(uv, p);
    float3 along = evalReceiptSheet(uv + float2(0.35, 0.0), p).xyz - pt.xyz;
    float3 down  = evalReceiptSheet(uv + float2(0.0, 0.35), p).xyz - pt.xyz;

    float4 clip = float4(
        pt.x * 2.0 / max(1.0, p.x),
        1.0 - 2.0 * (pt.y + viewport.x) / max(1.0, viewport.y),
        0.7 - pt.z / 150.0,
        1.0
    );

    ReceiptVertex out;
    out.clip = clip;
    out.worldPos = pt.xyz;
    out.paperUV = uv;
    out.normal = normalize(cross(along, down));
    out.crease = pt.w;
    return out;
}

fragment float4 receiptPaperFragment(
    ReceiptVertex v [[stage_in]],
    constant float4 &p [[buffer(0)]],
    texture2d<float> ink [[texture(0)]]
) {
    float2 uv = v.paperUV;
    // Serrated thermal-receipt top/bottom tear edge
    float tooth = 3.0 * abs(fract(uv.x / 5.5) - 0.5);
    float wear = smoothstep(0.10, 0.96, uv.y / max(1.0, p.y));
    float indent = 0.45 + wear * (1.8 + 2.4 * paperFacets(uv / 22.0) + 1.2 * receiptNoise(uv / 8.0));
    float edge = min(min(uv.y, p.y - uv.y) - tooth, p.x * 0.5 - 2.0 - abs(uv.x) - indent);
    float alpha = smoothstep(-0.5, 0.5, edge / max(0.01, fwidth(edge)));
    if (alpha <= 0.001) {
        discard_fragment();
    }

    float3 n = normalize(v.normal);
    bool front = n.z >= 0.0;
    if (!front) n = -n;

    float2 eps = float2(0.85, 0.0);
    float2 slope = float2(
        paperWrinkles(uv + eps) - paperWrinkles(uv - eps),
        paperWrinkles(uv + eps.yx) - paperWrinkles(uv - eps.yx)
    ) / 1.7;
    n.xy -= slope * n.z * (0.30 + 2.45 * wear + 1.25 * v.crease);

    float ridge = sin(creasePhaseAt(uv, p));
    n.y += wear * (1.0 - v.crease) * 1.65 * ridge * exp(-28.0 * ridge * ridge);

    float3 lightDir = normalize(float3(-0.48, -0.64, 1.0));
    float ndl = dot(normalize(n), lightDir);
    float shade = 0.33 * (1.0 - ndl);
    shade += 0.22 * v.crease * (1.0 - smoothstep(4.0, 24.0, v.worldPos.z));
    shade = mix(0.33 * (1.0 - lightDir.z), shade, 0.42);

    float3 paper = float3(1.01, 1.00, 0.978) - shade * float3(1.0, 0.96, 0.87);
    paper += 0.020 * (receiptHash(floor(uv * 2.0)) - 0.5);

    constexpr sampler printSampler(address::clamp_to_edge, filter::linear);
    float2 texUV = float2(0.5 + uv.x / max(1.0, p.x), uv.y / max(1.0, p.y));
    float printed = 1.0 - ink.sample(printSampler, texUV).r;
    float readability = mix(1.0, 0.48 * smoothstep(0.0, 0.65, n.z), v.crease);
    paper *= 1.0 - printed * (front ? readability : 0.025);

    return float4(paper * alpha, alpha);
}
