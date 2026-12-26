/// The picture is drawn by these GPU programs. They compile when the app starts,
/// so the project builds without Apple's separate Metal toolchain download.
///
/// 1. clean:   removes noise from the raw scan and steadies it over time.
/// 2. surface: enlarges the scan with smooth, sharp outlines.
/// 3. night:   lights the surface and colors it for the chosen look.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 focal;
    float2 center;
    float2 texel;
    float2 extent;
    float2 pixel;
    float range;
    float time;
    int mode;
    float cameraMix;
    float shadows;
    float outlines;
    float brightness;
    float richness;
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

// Reads a slider: a at the left end, b in the middle, c at the right end.
static float dial(float x, float a, float b, float c) {
    return x < 0.5 ? mix(a, b, x * 2.0) : mix(b, c, x * 2.0 - 1.0);
}

// ---- Pass 1 ----
// Red holds depth in meters. Green counts frames since it was last measured.
fragment float4 clean_fragment(Varyings in [[stage_in]],
                               texture2d<float> raw [[texture(0)]],
                               texture2d<float> previous [[texture(1)]],
                               constant float &smoothness [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int2 last = int2(int(raw.get_width()) - 1, int(raw.get_height()) - 1);
    float d = raw.read(uint2(p)).r;
    float4 old = previous.read(uint2(p));

    if (!is_valid(d)) {
        float age = old.g + 1.0;
        return (old.r > 0.0 && age < 6.0) ? float4(old.r, age, 0.0, 1.0) : float4(0.0, 0.0, 0.0, 1.0);
    }

    // The scanner smears outlines into a ramp between near and far.
    // Snap points on a ramp to whichever side they are closer to.
    float low = d;
    float high = d;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            float s = raw.read(uint2(clamp(p + int2(x, y), int2(0, 0), last))).r;
            if (!is_valid(s)) { continue; }
            low = min(low, s);
            high = max(high, s);
        }
    }
    if (high - low > 0.16 * low) {
        d = (d - low < high - d) ? low : high;
    }

    float blur = dial(smoothness, 0.5, 10.0, 26.0);
    float tolerance = dial(smoothness, 0.4, 1.0, 1.7);
    float sum = 0.0;
    float weights = 0.0;
    for (int y = -4; y <= 4; y++) {
        for (int x = -4; x <= 4; x++) {
            float s = raw.read(uint2(clamp(p + int2(x, y), int2(0, 0), last))).r;
            if (!is_valid(s)) { continue; }
            float gap = (s - d) / ((0.022 * d + 0.012) * tolerance);
            float w = exp(-float(x * x + y * y) / blur - gap * gap);
            sum += s * w;
            weights += w;
        }
    }
    d = weights > 0.001 ? sum / weights : d;

    // Average more over time when the point is holding still.
    float change = abs(old.r - d) / d;
    if (old.r > 0.0 && change < 0.05) {
        d = mix(old.r, d, mix(dial(smoothness, 0.9, 0.16, 0.07), dial(smoothness, 1.0, 0.6, 0.45), smoothstep(0.004, 0.03, change)));
    }
    return float4(d, 0.0, 0.0, 1.0);
}

// ---- Pass 2 ----
// Splits depth into a coarse part and a remainder. Two 16-bit channels then keep
// sub-millimeter detail, and still add up correctly after the GPU blends them.
static float4 pack_depth(float d) {
    float coarse = floor(d * 32.0) / 32.0;
    return float4(coarse, d - coarse, 0.0, 1.0);
}

fragment float4 surface_fragment(Varyings in [[stage_in]],
                                 texture2d<float> clean [[texture(0)]],
                                 constant float &smoothness [[buffer(0)]]) {
    float2 size = float2(float(clean.get_width()), float(clean.get_height()));
    int2 last = int2(int(clean.get_width()) - 1, int(clean.get_height()) - 1);
    float2 c = in.uv * size - 0.5;
    float2 base = floor(c);
    float2 part = c - base;
    float block = dial(smoothness, 1.2, 9.0, 9.0);

    float depths[36];
    float shares[36];
    float total = 0.0;
    float low = 1000.0;
    float high = 0.0;
    float measured = 0.0;
    for (int i = 0; i < 36; i++) {
        int x = i % 6 - 2;
        int y = i / 6 - 2;
        int2 q = clamp(int2(int(base.x) + x, int(base.y) + y), int2(0, 0), last);
        float s = clean.read(uint2(q)).r;
        float2 away = float2(float(x), float(y)) - part;
        // A round, smooth falloff that reaches zero at the edge of the 6 by 6 block.
        float w = max(1.0 - dot(away, away) / block, 0.0);
        w = w * w * w;
        total += w;
        depths[i] = s;
        shares[i] = w;
        if (s > 0.0) {
            measured += w;
            low = min(low, s);
            high = max(high, s);
        }
    }
    if (measured < 0.5 * total) { return float4(0.0, 0.0, 0.0, 1.0); }

    // Where near and far meet, the side that covers more of this spot wins.
    // Near gets a head start so that thin objects survive.
    // The dividing line follows a smooth curve instead of the scan's square grid.
    bool split = high - low > 0.17 * low;
    float middle = (low + high) * 0.5;
    float nearSum = 0.0;
    float nearShare = 0.0;
    float farSum = 0.0;
    float farShare = 0.0;
    for (int i = 0; i < 36; i++) {
        if (depths[i] <= 0.0) { continue; }
        if (!split || depths[i] < middle) {
            nearSum += depths[i] * shares[i];
            nearShare += shares[i];
        } else {
            farSum += depths[i] * shares[i];
            farShare += shares[i];
        }
    }
    float d = nearShare * 1.2 >= farShare ? nearSum / nearShare : farSum / farShare;
    return pack_depth(d);
}

// ---- Pass 3 ----
constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);

static float depth_at(texture2d<float> surface, float2 s) {
    float4 t = surface.sample(bilinear, s);
    return t.r + t.g;
}

static float3 point_at(float2 s, float d, constant Uniforms &u) {
    return float3((s - u.center) / u.focal * d, d);
}

static float noise_at(float2 p, float t) {
    return fract(sin(dot(p, float2(12.9898, 78.233)) + t * 43.17) * 43758.5453);
}

static float3 ramp(float v, float3 a, float3 b, float3 c, float3 d) {
    float x = clamp(v, 0.0, 1.0) * 3.0;
    if (x < 1.0) { return mix(a, b, x); }
    if (x < 2.0) { return mix(b, c, x - 1.0); }
    return mix(c, d, x - 2.0);
}

// Near is warm and bright, far is cool and deep.
static float3 distance_color(float t) {
    return t < 0.5
        ? ramp(t * 2.0, float3(1.00, 0.93, 0.70), float3(1.00, 0.70, 0.36), float3(0.98, 0.42, 0.36), float3(0.83, 0.24, 0.50))
        : ramp(t * 2.0 - 1.0, float3(0.83, 0.24, 0.50), float3(0.55, 0.22, 0.66), float3(0.29, 0.25, 0.68), float3(0.13, 0.20, 0.48));
}

fragment float4 night_fragment(Varyings in [[stage_in]],
                               texture2d<float> surface [[texture(0)]],
                               texture2d<float> luma [[texture(1)]],
                               constant Uniforms &u [[buffer(0)]]) {
    // Zoom. An extent under 1 crops the picture, and over 1 leaves a border.
    float2 view = 0.5 + (in.uv - 0.5) * u.extent;
    float2 outside = max(abs(view - 0.5) - 0.5, float2(0.0, 0.0));
    if (outside.x + outside.y > 0.0) { return float4(0.0, 0.0, 0.0, 1.0); }

    // The sensor is mounted sideways, so turn the upright picture to match it.
    // Staying four texels inside the border leaves room to measure slopes there.
    float2 margin = u.texel * 4.0;
    float2 s = margin + float2(view.y, 1.0 - view.x) * (1.0 - 2.0 * margin);
    float d = depth_at(surface, s);

    float lit = 0.0;
    float rim = 0.0;
    float seen = 0.0;
    float contour = 0.0;
    float open = 1.0;
    if (d > 0.05) {
        float2 ex = float2(u.texel.x * 1.6, 0.0);
        float2 ey = float2(0.0, u.texel.y * 1.6);
        float l = depth_at(surface, s - ex);
        float r = depth_at(surface, s + ex);
        float t = depth_at(surface, s - ey);
        float b = depth_at(surface, s + ey);

        // Blend both sides of each axis, but ignore a side that falls off an edge.
        float3 p = point_at(s, d, u);
        float limit = 0.045 * d;
        float wl = abs(l - d) < limit ? 1.0 : 0.001;
        float wr = abs(r - d) < limit ? 1.0 : 0.001;
        float wt = abs(t - d) < limit ? 1.0 : 0.001;
        float wb = abs(b - d) < limit ? 1.0 : 0.001;
        float3 dx = ((point_at(s + ex, r, u) - p) * wr + (p - point_at(s - ex, l, u)) * wl) / (wl + wr);
        float3 dy = ((point_at(s + ey, b, u) - p) * wb + (p - point_at(s - ey, t, u)) * wt) / (wt + wb);
        float3 n = normalize(cross(dx, dy) + float3(0.0, 0.0, 0.0000001));
        if (dot(n, p) > 0.0) { n = -n; }

        // One lamp at the phone, and a softer one above and to the left of it.
        float3 toPhone = -normalize(p);
        float3 toLamp = normalize(float3(-1.1, 0.8, -0.1) - p);
        lit = 0.50 * pow(max(dot(n, toPhone), 0.0), 1.4) + 0.62 * pow(max(dot(n, toLamp), 0.0), 1.2) + 0.11;

        // Soft shadows where surfaces meet, from how much nearby shapes block the view.
        float reach = 0.32;
        float2 spread = min(u.focal * reach / d, float2(0.11, 0.11));
        float turn = noise_at(floor(in.position.xy), 0.0) * 6.2832;
        float blocked = 0.0;
        for (int i = 0; i < 14; i++) {
            float angle = turn + float(i) * 2.39996;
            float radius = sqrt((float(i) + 0.6) / 14.0);
            float2 q = clamp(s + float2(cos(angle), sin(angle)) * radius * spread, margin, 1.0 - margin);
            float qd = depth_at(surface, q);
            if (qd < 0.05) { continue; }
            float3 v = point_at(q, qd, u) - p;
            float away = length(v);
            blocked += max(dot(n, v) / (away + 0.01) - 0.12, 0.0) * (1.0 - smoothstep(reach, reach * 2.2, away));
        }
        open = clamp(1.0 - dial(u.shadows, 0.0, 2.1, 6.5) * blocked / 14.0, dial(u.shadows, 0.3, 0.16, 0.04), 1.0);

        // A fine highlight on the near side of every outline.
        float2 px = u.pixel * (u.mode == 4 ? 2.2 : 1.3) * dial(u.outlines, 1.0, 1.0, 2.6);
        float farthest = max(max(depth_at(surface, s + float2(px.x, 0.0)), depth_at(surface, s - float2(px.x, 0.0))),
                             max(depth_at(surface, s + float2(0.0, px.y)), depth_at(surface, s - float2(0.0, px.y))));
        rim = smoothstep(0.04, 0.14, (farthest - d) / d) * dial(u.outlines, 0.0, 1.0, u.mode == 4 ? 1.6 : 4.0);

        seen = 1.0 - smoothstep(u.range * 0.82, u.range, d);

        // One line every 25 cm, about the same thickness at any slope.
        float slope = length(float2(dx.z * u.pixel.x / ex.x, dy.z * u.pixel.y / ey.y));
        float f = fract(d * 4.0);
        float width = max(slope * 4.0 * 1.1, 0.0005);
        contour = (1.0 - smoothstep(width * 0.6, width * 1.6, min(f, 1.0 - f)))
                * (1.0 - smoothstep(0.15, 0.35, width)) * smoothstep(0.0006, 0.004, width);
    }

    float t = clamp(d / u.range, 0.0, 1.0);
    float glow = mix(0.88, 0.60, t);
    float shade = lit * open;
    float light = 1.0 - exp(-4.0 * luma.sample(bilinear, s).r);
    float grain = noise_at(floor(in.position.xy) * 0.7, u.time) - 0.5;
    float bright = dial(u.brightness, 0.45, 1.0, 1.9);
    float3 color;

    if (u.mode == 3) {
        float3 haze = float3(0.030, 0.040, 0.105);
        color = distance_color(t) * (0.22 + 1.05 * shade);
        color += rim * float3(1.0, 0.95, 0.9) * 0.22 * (1.0 - 0.6 * t);
        color = mix(haze, color, seen);
        color = mix(color, color * 0.55 + float3(light * 0.55), u.cameraMix);
        color = color * bright + grain * 0.012;
    } else if (u.mode == 4) {
        float3 ink = mix(float3(0.42, 1.0, 0.94), float3(0.42, 0.40, 1.0), smoothstep(0.1, 1.0, t));
        color = float3(0.010, 0.016, 0.035);
        color += ink * (0.20 * shade + contour * 0.62 + rim * 1.25) * glow * seen;
        color += float3(0.2, 0.34, 0.45) * light * u.cameraMix;
        color *= bright;
    } else {
        float v = shade * glow + rim * 0.26 * (1.0 - 0.5 * t);
        v = mix(0.045, v, seen);
        v = mix(v, v * 0.6 + light * 0.6, u.cameraMix);
        v *= bright;
        v += grain * (0.018 + 0.030 * v);
        if (u.mode == 0) {
            color = ramp(v, float3(0.004, 0.022, 0.018), float3(0.020, 0.300, 0.135), float3(0.220, 0.800, 0.340), float3(0.880, 1.000, 0.800));
        } else if (u.mode == 1) {
            color = ramp(v, float3(0.012, 0.016, 0.030), float3(0.190, 0.235, 0.330), float3(0.590, 0.665, 0.755), float3(1.000, 0.985, 0.945));
        } else {
            // Pure red light, because green or blue would undo your night vision.
            color = float3(0.03 + 0.97 * clamp(v, 0.0, 1.0), 0.05 * v, 0.02 * v);
        }
    }

    // Red stays pure red at any setting, to protect your night vision.
    if (u.mode != 2) {
        float gray = dot(color, float3(0.30, 0.59, 0.11));
        color = max(mix(float3(gray), color, dial(u.richness, 0.0, 1.0, 1.7)), float3(0.0));
    }

    float2 off = in.uv - 0.5;
    color *= 1.0 - 0.55 * dot(off, off);
    return float4(clamp(color, 0.0, 1.0), 1.0);
}
"""
