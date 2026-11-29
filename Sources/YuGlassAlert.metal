//
//  YuGlassAlert.metal
//  GlassAlert — liquid-glass card renderer.
//
//  The shape, refraction, blur pyramid and rim highlight follow Glassify
//  (github.com/dotdot911/Glassify, Apache-2.0) so the card looks like the
//  iOS 26 material. One rounded-rect element, no interactive content.
//

#include <metal_stdlib>
using namespace metal;

struct YGLUniforms {
    // halfWidth, halfHeight, radius, corner blend (1 = circular, 0 = superellipse)
    float4 rect;
    // innerAmount, 1/innerHeight, outerAmount, 1/outerHeight  (points)
    float4 lensIn;
    // refraction distance 0, distance 1, opacity, on
    float4 lensMix;
    // blurRadius (pt), backdrop px per pt, LOD bias, max LOD
    float4 blurCfg;
    // alpha0, alpha0-alpha1, alpha1-alpha2, alpha2-alpha3
    float4 blurAlpha;
    // blur distances 0..3 (pt)
    float4 blurDist;
    // backdrop uv origin.xy, 1/size.zw
    float4 map;
    // face colour matrix rows
    float4 faceCM[3];
    // bleed amount, 1/bleedHeight, bleed opacity, face opacity
    float4 bleedCfg;
    // bleed colour matrix rows
    float4 bleedCM[3];
    // holding tone on, distance 0, distance 1, white
    float4 sdr;
    // light dir.xy, cos(spread), 1/amount - 2
    float4 hlKey;
    float4 hlFill;
    // height, curvature, opacity, enabled
    float4 hlMisc;
    // rim colour matrix rows
    float4 hlCM[3];
    // card size in points
    float4 size;
};

struct YGLVertexOut {
    float4 position [[position]];
    float2 pt;
};

vertex YGLVertexOut ygl_fullscreen_vertex(uint vid [[vertex_id]],
                                          constant float4 &surfaceSize [[buffer(0)]]) {
    const float2 uv = float2((vid << 1) & 2, vid & 2);
    YGLVertexOut out;
    out.position = float4(uv * float2(2, -2) + float2(-1, 1), 0, 1);
    out.pt = uv * surfaceSize.xy;
    return out;
}

// ---------------------------------------------------------------- 13-tap mip

constexpr sampler kLinearClamp(filter::linear, address::clamp_to_edge);

kernel void ygl_downsample13(texture2d<float, access::sample> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const float2 texel = 1.0f / float2(src.get_width(), src.get_height());
    const float2 uv = (float2(gid) * 2.0f + 1.0f) * texel;

    float4 a = src.sample(kLinearClamp, uv + texel * float2(-2, -2));
    float4 b = src.sample(kLinearClamp, uv + texel * float2(0, -2));
    float4 c = src.sample(kLinearClamp, uv + texel * float2(2, -2));
    float4 d = src.sample(kLinearClamp, uv + texel * float2(-1, -1));
    float4 e = src.sample(kLinearClamp, uv + texel * float2(1, -1));
    float4 f = src.sample(kLinearClamp, uv + texel * float2(-2, 0));
    float4 g = src.sample(kLinearClamp, uv);
    float4 h = src.sample(kLinearClamp, uv + texel * float2(2, 0));
    float4 i = src.sample(kLinearClamp, uv + texel * float2(-1, 1));
    float4 j = src.sample(kLinearClamp, uv + texel * float2(1, 1));
    float4 k = src.sample(kLinearClamp, uv + texel * float2(-2, 2));
    float4 l = src.sample(kLinearClamp, uv + texel * float2(0, 2));
    float4 m = src.sample(kLinearClamp, uv + texel * float2(2, 2));

    float4 sum = (d + e + i + j) * 0.5f;
    sum += (a + b + g + f) * 0.125f;
    sum += (b + c + h + g) * 0.125f;
    sum += (f + g + l + k) * 0.125f;
    sum += (g + h + m + l) * 0.125f;
    dst.write(sum * 0.25f, gid);
}

// --------------------------------------------------------------------- shape

constant float kSupercircleK = 1.5286649f;

static float cornerPoly(float t) {
    return (((-0.926054f * t + 3.15601f) * t - 3.64122f) * t + 1.26803f) * t + 0.268531f;
}

// Apple's continuous corner in the first quadrant, as (distance, outward normal).
static float3 supercircleQuadrant(float2 p, float2 b, float r, float2 k) {
    const float R = r * kSupercircleK;
    const float rr = mix(R, r, max(k.x, k.y));
    const float2 q = p - b + rr;
    const float2 a = max(float2(0), (p - b + R) / R);
    const float len = length(a);
    const float mx = max(a.x, a.y);
    const float t = mx == 0 ? 0 : saturate(min(a.x, a.y) / mx);
    const float fSc = len + 1 - 1 / (1 - t * t * saturate(len) * cornerPoly(t));
    const float fCirc = length(max(float2(0), a * kSupercircleK - (kSupercircleK - 1))) * (1 / kSupercircleK) +
                        (1 - 1 / kSupercircleK);
    const float dx = mix(fSc, fCirc, k.x);
    const float dy = mix(fSc, fCirc, k.y);
    const float s = a.y > a.x ? 1 : -1;
    const float w = saturate(0.5f - s + s * t);
    const float m = mix(dx, dy, w) - 1;
    const float d = min(max(q.x, q.y), 0.f) + R * m;
    float2 n;
    if (q.x + q.y > 0 && any(q > 0)) n = normalize(max(q, float2(0)));
    else n = q.x > q.y ? float2(1, 0) : float2(0, 1);
    return float3(d, n);
}

static float3 yglSDF(float2 pt, constant YGLUniforms &u) {
    const float2 local = pt - u.rect.xy;
    const float2 b = u.rect.xy;
    const float2 p = abs(local);
    const float r = u.rect.z;
    float3 s;
    if (r < 1e-3f) {
        const float2 q = p - b;
        s.x = length(max(q, float2(0))) + min(max(q.x, q.y), 0.f);
        s.yz = q.x > q.y ? float2(1, 0) : float2(0, 1);
    } else {
        const float blend = clamp(u.rect.w, 0.f, 1.f);
        s = supercircleQuadrant(p, b, r, float2(blend, blend));
    }
    s.yz *= select(float2(1), float2(-1), local < 0);
    return s;
}

// ------------------------------------------------------------------- helpers

constexpr sampler kBackdropSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);

static float3 applyCM(constant float4 *m, float3 c) {
    return float3(dot(m[0].xyz, c) + m[0].w, dot(m[1].xyz, c) + m[1].w, dot(m[2].xyz, c) + m[2].w);
}

static float lensFn(float d, float amount, float invHeight) {
    const float t = saturate(-d * invHeight);
    return amount - amount * saturate(sqrt((2 - t) * t));
}

static float ramp(float x, float a, float b) {
    return b == a ? (x >= a ? 1.f : 0.f) : saturate((x - a) / (b - a));
}

static float blurFactor(float x, constant YGLUniforms &u) {
    return u.blurAlpha.x - u.blurAlpha.y * ramp(x, u.blurDist.x, u.blurDist.y) -
           u.blurAlpha.z * ramp(x, u.blurDist.y, u.blurDist.z) -
           u.blurAlpha.w * ramp(x, u.blurDist.z, u.blurDist.w);
}

// The blur pyramid level that a radius in points maps to.
static float lodFor(float radiusPt, constant YGLUniforms &u) {
    const float r = radiusPt * u.blurCfg.y;
    return clamp(max(0.f, log2(r < 2 ? r * 0.5f + 1 : r)) + u.blurCfg.z, 0.f, u.blurCfg.w);
}

static float lobe(float2 n, float4 l) {
    return saturate((dot(l.xy, n) - l.z) / max(1 - l.z, 1e-6f));
}

static float schlickBias(float i, float k) { return i / max(1 + (1 - i) * k, 1e-6f); }

static float3 unpremul(float4 c) { return c.rgb / max(c.a, 1e-6f); }

static float2 uvOf(float2 pt, constant YGLUniforms &u) { return u.map.xy + pt * u.map.zw; }

// ------------------------------------------------------------------ fragment

fragment float4 ygl_glass_fragment(YGLVertexOut in [[stage_in]],
                                   constant YGLUniforms &u [[buffer(0)]],
                                   texture2d<float> backdrop [[texture(0)]]) {
    const float3 s = yglSDF(in.pt, u);
    const float d = s.x;
    const float2 n = s.yz;
    const float fw = max(fwidth(d), 1e-4f);
    const float face = saturate(0.5f - d / fw);
    if (face <= 0.0f) discard_fragment();

    // Refraction: bend the backdrop along the outward normal, strongest at the rim.
    const float hi = lensFn(d, u.lensIn.x, u.lensIn.y);
    const float gb = u.blurCfg.x * blurFactor(hi + d, u);
    const float lod = lodFor(gb, u);
    float4 c = backdrop.sample(kBackdropSampler, uvOf(in.pt + hi * n, u), level(lod));

    // A second, wider lobe blends in toward the very edge.
    if (u.lensMix.w > 0.0f && u.lensMix.z > 0.0f) {
        const float ho = lensFn(d, u.lensIn.z, u.lensIn.w);
        const float gbo = u.blurCfg.x * blurFactor(ho + d, u);
        const float4 c2 = backdrop.sample(kBackdropSampler, uvOf(in.pt + ho * n, u), level(lodFor(gbo, u)));
        c = mix(c, c2, ramp(d, u.lensMix.x, u.lensMix.y) * u.lensMix.z);
    }

    float3 rgb = unpremul(c);
    rgb = mix(rgb, applyCM(u.faceCM, rgb), u.bleedCfg.w);

    // Colour bleed: the backdrop's own colour, saturated, at the rim.
    if (u.bleedCfg.z > 0.0f) {
        const float hb = lensFn(d, u.bleedCfg.x, u.bleedCfg.y);
        const float3 bl = applyCM(u.bleedCM, unpremul(backdrop.sample(kBackdropSampler, uvOf(in.pt + hb * n, u),
                                                                     level(lodFor(u.blurCfg.x, u)))));
        const float3 lum = float3(dot(rgb, float3(0.2125f, 0.7154f, 0.0721f)));
        const float k = u.bleedCfg.z * lum.x * u.bleedCfg.z * lum.x;
        rgb = mix(rgb, bl, saturate(k * 0.25f));
    }

    // Holding tone: slightly dim toward the rim, as Core Animation does on SDR.
    if (u.sdr.x > 0.0f) {
        const float t = d < u.sdr.y ? 1.f : (d >= u.sdr.z ? 0.f : 1 - (d - u.sdr.y) / (u.sdr.z - u.sdr.y));
        rgb = mix(rgb, u.sdr.w * rgb, saturate(t));
    }

    float4 out = float4(rgb, 1.0f);

    // Rim highlight: a thin band just inside the edge, lit by the key and fill lobes.
    if (u.hlMisc.w > 0.0f) {
        const float g = max(length(n), 1e-6f);
        const float e = -d / g;
        const float height = u.hlMisc.x;
        const float t = saturate(e / height);
        const float prof = mix(t < 1 ? 1.f : 0.f, 1 - t, u.hlMisc.y);
        const float fe = max(fwidth(e), 1e-4f);
        const float band = saturate(e / fe + 0.5f) * prof * saturate((height - e) / fe + 0.5f);
        if (e >= -5 && band > 0) {
            const float ik = schlickBias(band * lobe(n, u.hlKey), u.hlKey.w);
            const float ifl = schlickBias(band * lobe(n, u.hlFill), u.hlFill.w);
            const float i = saturate(ik + ifl) * u.hlMisc.z;
            const float3 lit = saturate(applyCM(u.hlCM, out.rgb));
            out.rgb = mix(out.rgb, lit * out.a, i);
        }
    }

    return float4(out.rgb * face, out.a * face);
}