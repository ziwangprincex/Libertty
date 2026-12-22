/// Metal shaders, compiled at launch with `MTLDevice.makeLibrary(source:)`
/// (the Command Line Tools have no offline `metal` compiler). Layouts must
/// match `RectInstance`, `GlyphInstance`, `EffectInstance` and `Uniforms` in TerminalRenderer.swift.
let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct Uniforms {
    float2 viewport;   // drawable size, px
    float2 atlasSize;  // glyph atlas size, px
    float2 offset;     // moves everything (smooth scrolling), px
};

struct RectInstance {
    float4 rect;       // x, y, w, h in px from the top-left
    uint color;        // RGBA8, R in the low byte
    uint corners;      // corner radii, px: top-left in the low byte, then top-right, bottom-right, bottom-left
    uint shape;        // bit 0: a fillet, round the corner bits 1-2 name (0 tl, 1 tr, 2 br, 3 bl)
    uint pad0;
};

struct GlyphInstance {
    float4 rect;       // destination, px
    float4 uv;         // atlas region, px
    uint color;        // tint for mask glyphs
    uint flags;        // bit 0: color glyph
    uint pad0, pad1;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
    uint flags [[flat]];
};

static float4 to_clip(float2 px, float2 viewport) {
    return float4(px.x / viewport.x * 2.0 - 1.0, 1.0 - px.y / viewport.y * 2.0, 0.0, 1.0);
}

// Four vertices per instance, drawn as a triangle strip.
static float2 corner(uint vid) { return float2(vid & 1, vid >> 1); }

struct RectOut {
    float4 position [[position]];
    float2 local;              // px from the rect's top-left
    float4 color;
    float2 size [[flat]];
    uint corners [[flat]];
    uint shape [[flat]];
};

// How much of the pixel at `p` (px inside a rect of `size`) its shape
// covers: rounded corners cut off outside their quarter circles; a fillet
// (the inside of a stepped outline's corner) is its square without the
// quarter disk round one corner. Square corners: all of it.
static float shape_coverage(float2 p, float2 size, uint corners, uint shape) {
    if (shape & 1u) {
        uint k = (shape >> 1) & 3u;
        float2 c = float2((k == 1u || k == 2u) ? size.x : 0.0, k >= 2u ? size.y : 0.0);
        return clamp(distance(p, c) - size.x + 0.5, 0.0, 1.0);
    }
    if (corners == 0u) return 1.0;
    bool right = p.x > size.x * 0.5, bottom = p.y > size.y * 0.5;
    uint shift = bottom ? (right ? 16u : 24u) : (right ? 8u : 0u);
    float r = float((corners >> shift) & 0xffu);
    // Distances from the corner's two edges.
    float2 q = float2(right ? size.x - p.x : p.x, bottom ? size.y - p.y : p.y);
    if (r <= 0.0 || q.x >= r || q.y >= r) return 1.0;
    return clamp(r - distance(q, float2(r)) + 0.5, 0.0, 1.0);
}

vertex RectOut rect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                           constant RectInstance *rects [[buffer(0)]],
                           constant Uniforms &u [[buffer(1)]]) {
    RectInstance r = rects[iid];
    float2 c = corner(vid);
    RectOut out;
    out.position = to_clip(r.rect.xy + u.offset + c * r.rect.zw, u.viewport);
    out.local = c * r.rect.zw;
    out.size = r.rect.zw;
    out.color = unpack_unorm4x8_to_float(r.color);
    out.corners = r.corners;
    out.shape = r.shape;
    return out;
}

fragment float4 rect_fragment(RectOut in [[stage_in]]) {
    float a = in.color.a;
    if (in.corners != 0u || in.shape != 0u) a *= shape_coverage(in.local, in.size, in.corners, in.shape);
    return float4(in.color.rgb * a, a);  // premultiplied
}

// Cursor effects and the copy shine: a quad of any four corners (top-left,
// top-right, bottom-left, bottom-right), shaded by its kind from where the
// pixel is. Coordinates are the grid's px, before smooth scrolling's offset.
struct EffectInstance {
    float4 ab;         // corners 0 and 1
    float4 cd;         // corners 2 and 3
    float4 a;          // by kind
    float4 b;          // by kind
    float4 cursorMask; // cursor rect in pixels; empty for non-cursor effects
    uint color;        // RGBA8
    uint kind;         // EffectInstance.Kind
    uint corners;      // shine: its rect's rounded corners (as RectInstance's)
    uint displayP3;
};

struct EffectOut {
    float4 position [[position]];
    float2 px;
    float2 local;
    float4 color;
    float4 a [[flat]];
    float4 b [[flat]];
    float4 cursorMask [[flat]];
    float4 ab [[flat]];
    float4 cd [[flat]];
    float2 viewport [[flat]];
    float2 size [[flat]];
    uint kind [[flat]];
    uint corners [[flat]];
    uint displayP3 [[flat]];
};

vertex EffectOut effect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant EffectInstance *effects [[buffer(0)]],
                               constant Uniforms &u [[buffer(1)]]) {
    EffectInstance e = effects[iid];
    float2 p = vid == 0u ? e.ab.xy : vid == 1u ? e.ab.zw : vid == 2u ? e.cd.xy : e.cd.zw;
    if (e.kind == 9u || e.kind == 10u) {
        // Cover the whole hexagon, including its one-pixel antialiased boundary.
        float2 lo = min(min(e.ab.xy, e.ab.zw), min(e.cd.xy, e.a.zw - e.b.xy));
        float2 hi = max(max(e.ab.xy, e.ab.zw), max(e.cd.xy, e.a.zw + e.b.xy));
        p = mix(lo - 1.0, hi + 1.0, corner(vid));
    } else if (e.kind >= 5u && e.kind <= 8u) {
        p += (2.0 * corner(vid) - 1.0) * u.viewport.y * 0.16;
    }
    EffectOut out;
    out.position = to_clip(p + u.offset, u.viewport);
    out.px = p;
    out.size = float2(e.ab.z - e.ab.x, e.cd.y - e.ab.y);
    out.local = corner(vid) * out.size;
    out.color = unpack_unorm4x8_to_float(e.color);
    out.a = e.a;
    out.b = e.b;
    out.cursorMask = e.cursorMask;
    out.ab = e.ab;
    out.cd = e.cd;
    out.displayP3 = e.displayP3;
    out.viewport = u.viewport;
    out.kind = e.kind;
    out.corners = e.corners;
    return out;
}

// A rounded box's signed distance (negative inside), `half` its half size.
static float round_box(float2 p, float2 half_size, float r) {
    float2 q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

static float3 linear_srgb(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

// The cursor overlay is authored in sRGB regardless of the terminal's drawable.
static float3 srgb_to_display_p3(float3 rgb) {
    float3 c = linear_srgb(rgb);
    float3 p = float3(dot(c, float3(0.822462, 0.177538, 0.0)),
                      dot(c, float3(0.033194, 0.966806, 0.0)),
                      dot(c, float3(0.017083, 0.072397, 0.910520)));
    return select(1.055 * pow(p, 1.0 / 2.4) - 0.055, p * 12.92, p <= 0.0031308);
}

static float3 boost_chroma(float3 rgb, float factor) {
    return mix(float3(dot(rgb, float3(0.299, 0.587, 0.114))), rgb, factor);
}

// Distance to the trail polygon, including coincident corners at the end of a jump.
template <uint N>
static float polygon_distance(float2 p, thread const float2 (&vertices)[N]) {
    float nearest = INFINITY;
    bool inside = false;
    for (uint i = 0; i < N; ++i) {
        float2 v = vertices[i], w = vertices[(i + 1u) % N];
        float2 e = w - v, q = p - v;
        float2 r = q - e * saturate(dot(q, e) / max(dot(e, e), 1e-8));
        nearest = min(nearest, dot(r, r));
        if ((v.y > p.y) != (w.y > p.y) && q.x < e.x * q.y / e.y) inside = !inside;
    }
    return (inside ? -1.0 : 1.0) * sqrt(nearest);
}

// Two successive mixes over the terminal, kept premultiplied until the final blend.
static float4 glow_layer(float4 under, float3 rim, float3 body, float2 coverage) {
    return mix(mix(under, float4(rim, 1), coverage.x), float4(body, 1), coverage.y);
}

fragment float4 effect_fragment(EffectOut in [[stage_in]]) {
    float alpha = in.color.a;
    float3 rgb = in.color.rgb;
    if (all(in.px >= in.cursorMask.xy) && all(in.px < in.cursorMask.xy + in.cursorMask.zw)) return float4(0);
    switch (in.kind) {
    case 2u: { // Comet. Its soft head still glows when the tail catches up.
        float age = in.b.z;
        float2 head = in.a.zw;
        float2 axis = (head - in.a.xy) * pow(1.0 - age, 3.0);
        float t = saturate(1.0 + dot(in.px - head, axis) / max(dot(axis, axis), 0.0001));
        float d = distance(in.px, head - axis * (1.0 - t));
        float radius = max(1.0, in.b.y * 0.84 * mix(0.2, 1.0, t));
        float headRadius = max(1.0, in.b.y * 0.84);
        float2 r = float2(d / radius, distance(in.px, head) / headRadius);
        float2 core = 1.0 - smoothstep(0.35, 1.0, r);
        float2 glow = core + 0.55 * exp(-r * r * 0.2);
        alpha = saturate(max(t * glow.x, glow.y) * (1.0 - age));
        rgb = mix(rgb, float3(1), 0.25 * max(core.x, core.y));
        break;
    }
    case 3u: {
        // An outline: a rounded box round a.xy, a.zw its half size, b.x its
        // corner radius, b.y the line's width, b.z its strength.
        float d = round_box(in.px - in.a.xy, in.a.zw, in.b.x);
        alpha = in.b.z * clamp(in.b.y * 0.5 - abs(d) + 0.5, 0.0, 1.0);
        break;
    }
    case 4u: {
        // The copy shine: a slanted band across the selection, centred at
        // a.x, a.y its half width, a.z its slant (px across per px down
        // from b.x), a.w its strength.
        float x = in.px.x + (in.px.y - in.b.x) * in.a.z;  // leaning right, as a glint does
        float band = 1.0 - smoothstep(0.0, in.a.y, abs(x - in.a.x));
        alpha = in.a.w * band * band * shape_coverage(in.local, in.size, in.corners, 0u);
        break;
    }
    case 5u: // Blaze
    case 6u: // Blaze (Tapered)
    case 7u: // Blaze (No Trail)
    case 8u: { // Frozen
        float2 axis = in.a.zw - in.a.xy;
        float travel = max(length(axis), 0.001);
        float box = round_box(in.px - in.a.zw, in.b.xy, 0.0);
        float scale = in.viewport.y * 0.5;
        float3 accent = in.kind == 8u ? float3(0, 0, 1) : linear_srgb(rgb * 0.6);
        float3 center = in.kind == 8u ? float3(0.502, 0.98, 1) : linear_srgb(rgb);
        if (in.kind == 5u) {
            accent = boost_chroma(accent, 1.5);
            center = boost_chroma(center, 1.5);
        }
        float4 glow = float4(0);
        if (in.kind != 7u) {
            float2 edge = float2(axis.x * axis.y < 0.0 ? in.b.x : -in.b.x, in.b.y);
            float2 polygon[] = {in.a.zw + edge, in.a.zw - edge, in.a.xy - edge, in.a.xy + edge};
            if (in.kind == 6u) {
                polygon[2] = polygon[1];
                polygon[1] = in.a.zw + select(-in.b.xy, in.b.xy, axis > 0.0);
                polygon[3] = in.a.xy;
            }
            float dist = polygon_distance(in.px, polygon) / scale + 0.007;
            float2 coverage = smoothstep(0.0, 1.0, float2(0.007, 0.006) / max(dist, 1e-8));
            glow = glow_layer(glow, accent, center, coverage);
        }
        float halo = smoothstep(0.0, 1.0, 0.004 / max(box / scale + 0.002, 1e-8));
        glow = glow_layer(glow, accent, center, float2(halo));
        rgb = glow.rgb / max(glow.a, 1e-8);
        float reach = travel * pow(1.0 - in.b.z, 3.0);
        alpha = glow.a * smoothstep(0.0, 1.0, reach / max(box, 1e-8));
        break;
    }
    case 9u: // Rainbow plasma
    case 10u: { // Gradient, cycling through gold, mint and blue
        float2 tip = in.cd.zw, opposite = 2.0 * in.a.zw - tip;
        float2 outline[] = {in.ab.xy, in.ab.zw, float2(tip.x, opposite.y), tip,
                            float2(opposite.x, tip.y), in.cd.xy};
        alpha = 1.0 - smoothstep(-1.0, 1.0, polygon_distance(in.px, outline));
        if (alpha == 0.0) return float4(0);
        float2 uv = (in.position.xy * 2.0 - in.viewport) / in.viewport.y;
        uv.y = -uv.y;
        float time = in.b.w;
        if (in.kind == 9u) {
            float wave = sin(uv.x * 10.0 + time) + sin(uv.y * 10.0 + time * 4.5)
                       + sin((uv.x + uv.y) * 10.0 + time * 0.5) + sin(length(uv) * 10.0 + time * 2.0);
            rgb = 0.5 + 0.5 * sin(wave * (6.28 / 4.0) + float3(0, 2.09, 4.18));
            rgb *= 1.0 - smoothstep(0.0, max(distance(in.a.xy, in.a.zw), 0.001), distance(in.px, in.a.zw));
        } else {
            const float3 colors[] = {float3(1, 0.843, 0), float3(0.216, 1, 0.58), float3(0, 0.663, 1)};
            float band = fract((uv.y + 1.0) * 0.5 * sin(time)) * 3.0;
            uint index = uint(band) % 3u;
            rgb = mix(colors[index], colors[(index + 1u) % 3u], fract(band));
        }
        rgb = saturate(boost_chroma(rgb, 1.8));
        break;
    }
    case 11u: // Warp and Sweep use the linearized cursor color.
        rgb = linear_srgb(rgb);
        break;
    default:
        break;  // solid
    }
    rgb = saturate(rgb);
    if (in.displayP3 != 0u) rgb = srgb_to_display_p3(rgb);
    return float4(rgb * alpha, alpha);
}

vertex VertexOut glyph_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                              constant GlyphInstance *glyphs [[buffer(0)]],
                              constant Uniforms &u [[buffer(1)]]) {
    GlyphInstance g = glyphs[iid];
    float2 c = corner(vid);
    VertexOut out;
    out.position = to_clip(g.rect.xy + u.offset + c * g.rect.zw, u.viewport);
    out.uv = (g.uv.xy + c * g.uv.zw) / u.atlasSize;
    out.color = unpack_unorm4x8_to_float(g.color);
    out.flags = g.flags;
    return out;
}

// Kitty graphics images: one textured quad each.
struct ImageInstance {
    float4 rect;       // destination, px
    float4 uv;         // source region, normalized
};

vertex VertexOut image_vertex(uint vid [[vertex_id]],
                              constant ImageInstance &img [[buffer(0)]],
                              constant Uniforms &u [[buffer(1)]]) {
    float2 c = corner(vid);
    VertexOut out;
    out.position = to_clip(img.rect.xy + u.offset + c * img.rect.zw, u.viewport);
    out.uv = img.uv.xy + c * img.uv.zw;
    out.color = float4(1);
    out.flags = 0;
    return out;
}

fragment float4 image_fragment(VertexOut in [[stage_in]],
                               texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(coord::normalized, filter::linear, address::clamp_to_edge);
    float4 c = image.sample(s, in.uv);  // straight RGBA
    return float4(c.rgb * c.a, c.a);
}

fragment float4 glyph_fragment(VertexOut in [[stage_in]],
                               texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler s(coord::normalized, filter::nearest, address::clamp_to_edge);
    float4 texel = atlas.sample(s, in.uv);  // premultiplied BGRA, swizzled to RGBA
    if (in.flags & 1u) {
        return texel * in.color.a;
    }
    float coverage = texel.a * in.color.a;
    return float4(in.color.rgb * coverage, coverage);
}
"""
