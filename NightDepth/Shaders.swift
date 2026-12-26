/// The picture is drawn by these GPU programs. They compile when the app starts,
/// so the project builds without Apple's separate Metal toolchain download.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 focal;
    float2 center;
    float2 texel;
    float range;
    float time;
    int mode;
    float cameraMix;
};

struct Varyings {
    float4 position [[position]];
    float2 uv;
};

vertex Varyings fullscreen_vertex(uint id [[vertex_id]]) {
    float2 corner = float2(float((id << 1) & 2), float(id & 2));
    Varyings out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2(corner.x, 1.0 - corner.y);
    return out;
}

// True for finite depths between 0 and 100 m. Works on the raw bits because
// fast math is allowed to assume that NaN never happens.
static bool is_valid(float d) {
    uint bits = as_type<uint>(d);
    return bits > 0u && bits < 0x42C80000u;
}

// Pass 1: remove noise without blurring edges, then steady it over time.
// Red holds depth in meters. Green counts frames since it was last measured.
fragment float4 clean_fragment(Varyings in [[stage_in]],
                               texture2d<float> raw [[texture(0)]],
                               texture2d<float> previous [[texture(1)]]) {
    int2 p = int2(in.position.xy);
    int2 last = int2(int(raw.get_width()) - 1, int(raw.get_height()) - 1);
    float d = raw.read(uint2(p)).r;
    float4 old = previous.read(uint2(p));

    if (!is_valid(d)) {
        float age = old.g + 1.0;
        return (old.r > 0.0 && age < 6.0) ? float4(old.r, age, 0.0, 1.0) : float4(0.0, 0.0, 0.0, 1.0);
    }

    float sum = 0.0;
    float weights = 0.0;
    for (int y = -3; y <= 3; y++) {
        for (int x = -3; x <= 3; x++) {
            float s = raw.read(uint2(clamp(p + int2(x, y), int2(0, 0), last))).r;
            if (!is_valid(s)) { continue; }
            float gap = (s - d) / (0.025 * d + 0.01);
            float w = exp(-float(x * x + y * y) / 7.0 - gap * gap);
            sum += s * w;
            weights += w;
        }
    }
    d = sum / max(weights, 0.0001);

    if (old.r > 0.0 && abs(old.r - d) < 0.04 * d) {
        d = mix(old.r, d, 0.4);
    }
    return float4(d, 0.0, 0.0, 1.0);
}

static float3 point_at(float2 s, float d, constant Uniforms &u) {
    return float3((s - u.center) / u.focal * d, d);
}

static float grain(float2 p, float t) {
    return fract(sin(dot(p, float2(12.9898, 78.233)) + t * 43.17) * 43758.5453);
}

static float3 distance_color(float t) {
    float3 a = float3(1.00, 0.27, 0.20);
    float3 b = float3(1.00, 0.78, 0.22);
    float3 c = float3(0.25, 0.85, 0.50);
    float3 d = float3(0.18, 0.55, 0.98);
    float3 e = float3(0.32, 0.20, 0.72);
    float x = clamp(t, 0.0, 1.0) * 4.0;
    if (x < 1.0) { return mix(a, b, x); }
    if (x < 2.0) { return mix(b, c, x - 1.0); }
    if (x < 3.0) { return mix(c, d, x - 2.0); }
    return mix(d, e, x - 3.0);
}

static float3 phosphor(float v, float3 tint) {
    // Tinted shadows and midtones that bleach toward white, like an image tube.
    float3 color = tint * v;
    return mix(color, float3(1.0, 1.0, 1.0), 0.55 * smoothstep(0.65, 1.25, v));
}

// Pass 2: light the depth as if a lamp sat on the phone.
fragment float4 night_fragment(Varyings in [[stage_in]],
                               texture2d<float> depth [[texture(0)]],
                               texture2d<float> luma [[texture(1)]],
                               constant Uniforms &u [[buffer(0)]]) {
    constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);

    // The sensor is mounted sideways, so turn the upright picture to match it.
    // Staying two texels inside the border leaves room to measure slopes there.
    float2 margin = u.texel * 2.0;
    float2 s = margin + float2(in.uv.y, 1.0 - in.uv.x) * (1.0 - 2.0 * margin);
    float2 ex = float2(u.texel.x * 1.5, 0.0);
    float2 ey = float2(0.0, u.texel.y * 1.5);

    float d = depth.sample(bilinear, s).r;
    float l = depth.sample(bilinear, s - ex).r;
    float r = depth.sample(bilinear, s + ex).r;
    float t = depth.sample(bilinear, s - ey).r;
    float b = depth.sample(bilinear, s + ey).r;

    float relief = 0.0;
    float edge = 0.0;
    float seen = 0.0;
    float contour = 0.0;
    if (d > 0.05) {
        // Use the flatter side of each axis so outlines stay crisp.
        float3 p = point_at(s, d, u);
        float3 dx = abs(r - d) < abs(d - l) ? point_at(s + ex, r, u) - p : p - point_at(s - ex, l, u);
        float3 dy = abs(b - d) < abs(d - t) ? point_at(s + ey, b, u) - p : p - point_at(s - ey, t, u);
        float3 n = normalize(cross(dx, dy) + float3(0.0, 0.0, 0.0000001));
        relief = pow(abs(dot(n, normalize(p))), 1.6);

        float bend = max(abs(l + r - 2.0 * d), abs(t + b - 2.0 * d)) / d;
        edge = smoothstep(0.025, 0.11, bend);
        seen = 1.0 - smoothstep(u.range * 0.9, u.range, d);

        // The scanner smears outlines into a steep ramp between near and far.
        // Lighting that ramp as if it were a surface would draw a black outline.
        float drop = max(min(abs(r - d), abs(d - l)), min(abs(b - d), abs(d - t))) / 1.5;
        relief = mix(relief, 0.6, smoothstep(0.02, 0.05, drop / d));

        // One line every 25 cm, about the same thickness at any slope.
        float f = fract(d * 4.0);
        float width = clamp(drop * 4.0 * 0.6, 0.004, 0.3);
        contour = 1.0 - smoothstep(width * 0.5, width, min(f, 1.0 - f));
    }

    float nearness = clamp(1.0 - d / u.range, 0.0, 1.0);
    float glow = mix(0.24, 1.25, pow(nearness, 0.8));
    float noise = grain(floor(in.position.xy / 2.0), u.time) - 0.5;
    float light = 1.0 - exp(-4.0 * luma.sample(bilinear, s).r);
    float3 color;

    if (u.mode == 3) {
        color = distance_color(d / u.range) * (0.25 + 0.85 * relief) * seen;
        color = mix(color, float3(1.0, 1.0, 1.0), edge * seen * 0.35);
        color = mix(color, color * 0.5 + float3(light * 0.6), u.cameraMix);
    } else if (u.mode == 4) {
        float line = max(edge, contour * 0.55) * seen * (0.35 + 0.65 * glow);
        color = float3(0.45, 0.95, 1.0) * (line + 0.05 * relief * seen);
        color += float3(0.2, 0.42, 0.45) * light * u.cameraMix;
    } else {
        float v = (0.10 + 0.95 * relief) * glow * seen + edge * seen * 0.28;
        v = mix(v, v * 0.6 + light * 0.65, u.cameraMix);
        v += noise * (0.05 + 0.06 * v) + 0.02;
        float3 tint = u.mode == 0 ? float3(0.30, 1.0, 0.36)
                    : u.mode == 1 ? float3(0.80, 0.92, 1.0)
                                  : float3(1.0, 0.10, 0.06);
        // Red keeps your eyes adjusted to the dark, so it never bleaches to white.
        color = u.mode == 2 ? tint * min(v, 1.0) : phosphor(max(v, 0.0), tint);
    }

    float2 fromCenter = in.uv - 0.5;
    color *= 1.0 - 0.45 * dot(fromCenter, fromCenter);
    return float4(clamp(color, 0.0, 1.0), 1.0);
}
"""
