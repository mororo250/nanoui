// The programs opengl.zig draws most of a frame with: the quads gl_quads.zig
// makes of the instances that need nothing else of shader.glsl. A renderer in
// software (SwiftShader) runs every branch of a shader at every pixel, so what
// these leave out is what makes them fast. FLAT_FS fills a rectangle of whole
// pixels, BOX_FS draws boxes, ROUNDED_FS what of them the rounded corners of
// a clip cut, SHADOW_FS shadows, GLYPH_FS glyphs, and SHAPE_FS lines and
// triangles, each computed as shader.glsl does, to the same pixels.

#if defined(FLAT_VS) || defined(QUICK_VS)
layout(location = 0) in vec2 a_at;     // the corner, in points (of a line: 0 or 1 along and across it)
layout(location = 1) in vec4 a_color;  // straight alpha, which a_opacity has exactly
layout(location = 5) in vec2 a_opacity; // of a_color, and of a box's border
uniform vec2 viewport;
flat out vec4 i_color;
#endif

#if defined(FLAT_VS)
void main() {
    gl_Position = vec4(a_at / viewport * vec2(2.0, -2.0) + vec2(-1.0, 1.0), 0.0, 1.0);
    i_color = vec4(a_color.rgb, a_opacity.x);
}
#endif

#if defined(FLAT_FS)
flat in vec4 i_color;
out vec4 frag;

void main() {
    frag = vec4(i_color.rgb * i_color.a, i_color.a);
}
#endif

#if defined(QUICK_VS)
layout(location = 2) in vec4 a_shape;  // a box's or shadow's rect; a line's or triangle's first two points; a glyph's uv at the corner
layout(location = 3) in vec4 a_more;   // a box's border color; a triangle's smooth edges, of 255
layout(location = 4) in vec3 a_misc;   // radius, border width (a shadow's blur), kind; a triangle's third point, kind
out vec2 v_local;
out vec2 v_world;
out vec2 v_uv;
flat out vec4 i_shape;
flat out vec4 i_more;
flat out vec3 i_misc;

void main() {
    vec2 p = a_at;
    if (a_misc.z == 6.0) {
        // A box along the line, a point past its round ends.
        vec2 a = a_shape.xy, b = a_shape.zw;
        float len = length(b - a);
        vec2 u = len > 0.0 ? (b - a) / len : vec2(1.0, 0.0);
        vec2 n = vec2(-u.y, u.x);
        float e = a_misc.y * 0.5 + 1.0;
        p = mix(a - u * e, b + u * e, a_at.x) + n * (a_at.y * 2.0 - 1.0) * e;
    }
    gl_Position = vec4(p / viewport * vec2(2.0, -2.0) + vec2(-1.0, 1.0), 0.0, 1.0);
    v_local = p - a_shape.xy;
    v_world = p;
    v_uv = a_shape.xy;
    i_color = vec4(a_color.rgb, a_opacity.x);
    i_shape = a_shape;
    i_more = vec4(a_more.rgb, a_opacity.y);
    i_misc = a_misc;
}
#endif

#if defined(BOX_FS) || defined(ROUNDED_FS) || defined(SHADOW_FS) || defined(GLYPH_FS) || defined(SHAPE_FS)
in vec2 v_local;
in vec2 v_world;
in vec2 v_uv;
flat in vec4 i_color;
flat in vec4 i_shape;
flat in vec4 i_more;
flat in vec3 i_misc;
out vec4 frag;
#endif

#if defined(SHAPE_FS)
float line_cover() {
    vec2 a = i_shape.xy, ab = i_shape.zw - i_shape.xy;
    float len2 = dot(ab, ab);
    float t = len2 > 0.0 ? clamp(dot(v_world - a, ab) / len2, 0.0, 1.0) : 0.0;
    vec2 off = v_world - (a + ab * t);
    float d = length(off);
    float grad = d > 0.0 ? (abs(off.x) + abs(off.y)) / d : 1.0;
    float aa = max(grad / scale, 0.0001) * 0.5;
    float hw = i_misc.y * 0.5;
    return 1.0 - smoothstep(hw - aa, hw + aa, d);
}

float edge_cover(vec2 p, vec2 q, float side, uint edge) {
    if ((uint(i_more.x * 255.0 + 0.5) & edge) == 0u) return 1.0;
    vec2 e = q - p;
    float len = max(length(e), 0.0001);
    float d = side * (e.x * (v_world.y - p.y) - e.y * (v_world.x - p.x)) / len;
    float aa = max((abs(e.x) + abs(e.y)) / len / scale, 0.0001) * 0.5;
    return smoothstep(-aa, aa, d);
}

float triangle_cover() {
    vec2 a = i_shape.xy, b = i_shape.zw, c = i_misc.xy;
    float area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    float side = area < 0.0 ? -1.0 : 1.0;
    return edge_cover(a, b, side, 1u) * edge_cover(b, c, side, 2u) * edge_cover(c, a, side, 4u);
}

void main() {
    float a = i_color.a * (i_misc.z == 6.0 ? line_cover() : triangle_cover());
    frag = vec4(i_color.rgb * a, a);
}
#endif

#if defined(GLYPH_FS)
uniform sampler2D atlas;

void main() {
    float a = texture(atlas, v_uv).r * i_color.a;
    frag = vec4(i_color.rgb * a, a);
}
#endif

#if defined(BOX_FS) || defined(ROUNDED_FS)
#if defined(ROUNDED_FS)
uniform vec4 clip;
uniform float clip_round;
#endif

void main() {
    vec2 half_size = i_shape.zw * 0.5;
    vec2 p = v_local - half_size;
    float r_abs = min(abs(i_misc.x), min(half_size.x, half_size.y));
    vec2 da = corner_sdf_aa(p, half_size, i_misc.x < 0.0 ? -r_abs : r_abs);
    float d = da.x;
    float aa = da.y;
    vec4 c = vec4(i_color.rgb * i_color.a, i_color.a);
    float bw = i_misc.y;
    if (bw > 0.0 && i_more.a > 0.0) {
        float inner = smoothstep(-bw - aa, -bw + aa, d);
        vec4 b = vec4(i_more.rgb * i_more.a, i_more.a);
        c = mix(c, b + c * (1.0 - b.a), inner);
    }
    frag = c * (1.0 - smoothstep(-aa, aa, d));
#if defined(ROUNDED_FS)
    frag *= rounded_clip(v_world, clip, clip_round);
#endif
}
#endif

#if defined(SHADOW_FS)
void main() {
    vec2 half_size = i_shape.zw * 0.5;
    float r_abs = min(abs(i_misc.x), min(half_size.x, half_size.y));
    float a = shadow_alpha(v_local - half_size, half_size, r_abs, max(i_misc.y, 0.25)) * i_color.a;
    if (a > 0.0) a = clamp(a + shadow_dither(v_world * scale), 0.0, 1.0);
    frag = vec4(i_color.rgb * a, a);
}
#endif
