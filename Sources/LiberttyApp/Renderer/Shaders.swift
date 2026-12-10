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
    uint color;        // RGBA8
    uint kind;         // 1 solid, 2 streak, 3 ring, 4 shine
    uint corners;      // shine: its rect's rounded corners (as RectInstance's)
    uint pad0;
};

struct EffectOut {
    float4 position [[position]];
    float2 px;
    float2 local;
    float4 color;
    float4 a [[flat]];
    float4 b [[flat]];
    float2 size [[flat]];
    uint kind [[flat]];
    uint corners [[flat]];
};

vertex EffectOut effect_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant EffectInstance *effects [[buffer(0)]],
                               constant Uniforms &u [[buffer(1)]]) {
    EffectInstance e = effects[iid];
    float2 p = vid == 0u ? e.ab.xy : vid == 1u ? e.ab.zw : vid == 2u ? e.cd.xy : e.cd.zw;
    EffectOut out;
    out.position = to_clip(p + u.offset, u.viewport);
    out.px = p;
    out.size = float2(e.ab.z - e.ab.x, e.cd.y - e.ab.y);
    out.local = corner(vid) * out.size;
    out.color = unpack_unorm4x8_to_float(e.color);
    out.a = e.a;
    out.b = e.b;
    out.kind = e.kind;
    out.corners = e.corners;
    return out;
}

static float3 hue(float h) {
    float3 k = fract(float3(h) + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0;
    return clamp(abs(k) - 1.0, 0.0, 1.0);
}

// A rounded box's signed distance (negative inside), `half` its half size.
static float round_box(float2 p, float2 half_size, float r) {
    float2 q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

fragment float4 effect_fragment(EffectOut in [[stage_in]]) {
    float alpha = in.color.a;
    float3 rgb = in.color.rgb;
    switch (in.kind) {
    case 2u: {
        // A streak from a.xy (its tail) to a.zw (its head), b.x wide at the
        // tail and b.y at the head, brighter toward the head; b.z its
        // strength; b.w >= 0: in every color, starting from that hue.
        float2 axis = in.a.zw - in.a.xy;
        float len = max(length(axis), 0.001);
        float2 n = axis / len;
        float2 v = in.px - in.a.xy;
        float along = dot(v, n);
        float t = clamp(along / len, 0.0, 1.0);
        float across = abs(dot(v, float2(-n.y, n.x)));
        float half_width = mix(in.b.x, in.b.y, t) * 0.5;
        float edge = clamp(half_width - across + 0.5, 0.0, 1.0) * clamp(along + 0.5, 0.0, 1.0) * clamp(len - along + 0.5, 0.0, 1.0);
        alpha = in.b.z * edge * t * t;
        if (in.b.w >= 0.0) rgb = hue(in.b.w + (1.0 - t) * 0.85);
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
    default:
        break;  // solid
    }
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
