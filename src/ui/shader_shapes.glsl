// The edges, clips and shadows of boxes, for the fragment shaders of
// shader.glsl and shader_quick.glsl, which opengl.zig puts after this.
#if !defined(QUAD_VS) && !defined(PASS_VS) && !defined(FLAT_VS) && !defined(QUICK_VS)
// The frame's pixels a point.
uniform float scale;

// The distance to a rounded box, and half a pixel's worth of it: what
// Metal takes from fwidth, exactly, as raster.zig computes it. GPUs whose
// derivatives are coarse (dFdx from one row of a 2×2 block, dFdy from one
// column) would make it twice that at a box's corners.
vec2 rounded_box_aa(vec2 p, vec2 half_size, float r) {
    vec2 q = abs(p) - half_size + r;
    vec2 m = max(q, 0.0);
    float len = length(m);
    float d = len + min(max(q.x, q.y), 0.0) - r;
    float grad = len > 0.0 ? (m.x + m.y) / len : 1.0;
    return vec2(d, max(grad / scale, 0.0001) * 0.5);
}

vec2 corner_sdf_aa(vec2 p, vec2 half_size, float r_in) {
    float r = min(abs(r_in), min(half_size.x, half_size.y));
    if (r <= 0.0 || r_in < 0.0) return rounded_box_aa(p, half_size, r);
    float dx = half_size.x - abs(p.x);
    float dy = half_size.y - abs(p.y);
    float a = min(dx, dy);
    float b_val = max(dx, dy);
    float half_long = (dy >= dx) ? half_size.y : half_size.x;
    float ext = min(1.52866495 * r, half_long);
    float d, grad;
    if (b_val >= ext) {
        d = -a;
        grad = 1.0;
    } else if (b_val >= 0.63149399 * r && a > -0.25 * r) {
        float span = max(ext - 0.63149399 * r, 1e-5);
        float u = clamp((ext - b_val) / span, 0.0, 1.0);
        float uu = u * u;
        float uuu = uu * u;
        const float c3 = 0.00759166, c4 = 0.06728002, c5 = 0.00003973;
        float indent = r * (c3 * uuu + c4 * uuu * u + c5 * uuu * uu);
        float slope = r * (3.0 * c3 * uu + 4.0 * c4 * uuu + 5.0 * c5 * uu * uu) / span;
        float inv_norm = 1.0 / sqrt(1.0 + slope * slope);
        d = (indent - a) * inv_norm;
        grad = (1.0 + slope) * inv_norm;
    } else {
        float cx = 0.950248 * r;
        float cr = 0.931599 * r;
        vec2 q = vec2(cx - dx, cx - dy);
        vec2 m = max(q, 0.0);
        float len = length(m);
        d = len + min(max(q.x, q.y), 0.0) - cr;
        grad = len > 0.0 ? (m.x + m.y) / len : 1.0;
    }
    return vec2(d, max(grad / scale, 0.0001) * 0.5);
}

// How much of `at` a clip whose corners are rounded lets through.
float rounded_clip(vec2 at, vec4 clip, float clip_round) {
    if (clip_round == 0.0) return 1.0;
    float corners = floor(abs(clip_round) / 4096.0);
    float rad = abs(clip_round) - corners * 4096.0;
    if (clip_round < 0.0) rad = -rad;
    vec2 ch = (clip.zw - clip.xy) * 0.5;
    vec2 q = at - clip.xy - ch;
    vec2 cd = corner_sdf_aa(q, ch, min(rad, min(ch.x, ch.y)));
    uint bit = q.y < 0.0 ? (q.x < 0.0 ? 1u : 2u) : (q.x < 0.0 ? 8u : 4u);
    return (uint(corners) & bit) != 0u ? 1.0 - smoothstep(-cd.y, cd.y, cd.x) : 1.0;
}

// Shadows as GPUI draws them (after Evan Wallace's "fast rounded rectangle
// shadows"): the box's coverage blurred by a Gaussian, exact along x with
// erf, sampled eight times along y.
float gaussian(float x, float sigma) {
    return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * 3.14159265358979) * sigma);
}

vec2 erf2(vec2 x) {
    vec2 s = sign(x), a = abs(x);
    x = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    x *= x;
    return s - s / (x * x);
}

float blur_along_x(float x, float y, float sigma, float corner, vec2 half_size) {
    float delta = min(half_size.y - corner - abs(y), 0.0);
    float curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    vec2 integral = 0.5 + 0.5 * erf2((x + vec2(-curved, curved)) * (sqrt(0.5) / sigma));
    return integral.y - integral.x;
}

float shadow_alpha(vec2 p, vec2 half_size, float corner, float sigma) {
    float c = abs(corner);
    float low = p.y - half_size.y;
    float high = p.y + half_size.y;
    float start = clamp(-3.0 * sigma, low, high);
    float end = clamp(3.0 * sigma, low, high);
    float step = (end - start) / 8.0;
    float y = start + step * 0.5;
    float alpha = 0.0;
    for (int k = 0; k < 8; k++) {
        alpha += blur_along_x(p.x, p.y - y, sigma, c, half_size) * gaussian(y, sigma) * step;
        y += step;
    }
    return alpha;
}

float shadow_dither(vec2 pos) {
    uint x = uint(pos.x), y = uint(pos.y);
    uint h1 = (x * 1664525u + y * 1013904223u) ^ 0x68bc21ebu;
    h1 ^= h1 >> 15;
    h1 *= 0x85ebca6bu;
    h1 ^= h1 >> 13;
    uint h2 = (x * 22695477u + y * 2891336453u) ^ 0x02e5be93u;
    h2 ^= h2 >> 15;
    h2 *= 0xc2b2ae35u;
    h2 ^= h2 >> 13;
    float u1 = float(h1 & 0xffffu) / 65535.0;
    float u2 = float(h2 & 0xffffu) / 65535.0;
    return (u1 + u2 - 1.0) * (0.5 / 255.0);
}
#endif

