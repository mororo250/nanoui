//! A frame's instances as the OpenGL renderer draws them: most as plain
//! quads for the two programs of shader_quick.glsl, the rest as they are,
//! for shader.glsl's. In software (SwiftShader) an instance costs as much
//! as a draw call, and a pixel costs every branch of its shader, needed or
//! not; so the quads are batched vertices, and what shows nothing (the
//! middle of a border, a box without a color) is left out.
//!
//! The pixels are those shader.glsl alone would draw (the smoothed edges of a
//! box drawn in parts can round to the next of 255 levels), and the order is
//! the instances'.
const std = @import("std");
const types = @import("types.zig");
const gpu = @import("gpu.zig");
const Instance = gpu.Instance;
const Kind = gpu.Kind;

/// A quad's corner, as shader_quick.glsl reads it. Colors are bytes, as the
/// frame's own are; what else a program needs stays in floats. So does how
/// opaque they are, apart: where see-through colors lie on each other the
/// roundings of bytes would add up.
pub const Vertex = extern struct {
    at: [2]f32,
    color: [4]u8,
    shape: [4]f32,
    more: [4]u8,
    misc: [3]f32,
    /// Of `color` and of `more`.
    opacity: [2]f32,
};

/// The order quad `n`'s corners are drawn in: the two triangles of a strip.
/// The same in every frame, for quads lie in the order they are drawn.
pub fn indices(n: u32) [6]u32 {
    const v = n * 4;
    return .{ v, v + 1, v + 2, v + 2, v + 1, v + 3 };
}

/// A quad as it is found, before its place in the frame is known.
const Quad = struct {
    /// Where it is; of a line or triangle, `shape` and `misc` tell.
    at: Rect,
    color: [4]u8,
    /// A glyph's uv, where `Vertex.shape` has the corner's.
    shape: [4]f32,
    more: [4]u8 = @splat(0),
    misc: [3]f32,
    opacity: [2]f32,
    batch: u32 = undefined,

    fn corners(one: *const Quad, program: Program, made: *[4]Vertex) void {
        const a = one.at;
        var places: [4][2]f32 = .{ .{ a[0], a[1] }, .{ a[2], a[1] }, .{ a[0], a[3] }, .{ a[2], a[3] } };
        made.* = @splat(.{ .at = undefined, .color = one.color, .shape = one.shape, .more = one.more, .misc = one.misc, .opacity = one.opacity });
        if (program == .glyph) {
            const uv = one.shape;
            for (made, [4][2]f32{ .{ uv[0], uv[1] }, .{ uv[2], uv[1] }, .{ uv[0], uv[3] }, .{ uv[2], uv[3] } }) |*corner, at| corner.shape = .{ at[0], at[1], 0, 0 };
        } else if (program == .shape) {
            places = if (one.misc[2] == Kind.segment)
                // The shader places a line's corners, as shader.glsl does.
                .{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }
            else
                // The triangle itself: its third corner twice.
                .{ one.shape[0..2].*, one.shape[2..4].*, one.misc[0..2].*, one.misc[0..2].* };
        }
        for (made, places) |*corner, at| corner.at = at;
    }
};

pub const Program = enum { flat, box, rounded, shadow, glyph, shape, full };

/// What one draw call draws: `count` quads, or instances of `full`, from
/// `first` on. `source` is the first instance it comes from.
pub const Batch = struct {
    program: Program,
    first: usize = 0,
    count: usize = 0,
    source: usize,
    /// For `rounded`, the clip and its corners (`Instance.clip_round`).
    clip: [5]f32 = no_clip,

    fn next(b: *Batch) usize {
        b.count += 1;
        return b.first + b.count - 1;
    }
};

const no_clip: [5]f32 = @splat(0);

/// A box with this many pixels away from its edges is drawn in parts.
const split_pixels = 2048;
/// And these are worth a draw call of their own, where none can take them.
const flat_pixels = 1024;
/// The side of the squares `Top` tells apart, in pixels.
const tile = 8;

pub const Quads = struct {
    found: std.ArrayList(Quad) = .empty,
    /// The corners of what was `found`, batch by batch (`indices`).
    vertices: std.ArrayList([4]Vertex) = .empty,
    /// The instances `full` draws, batch by batch.
    instances: std.ArrayList(Instance) = .empty,
    /// The batch of each instance of `full`, and where it is.
    whole: std.ArrayList([2]u32) = .empty,
    batches: std.ArrayList(Batch) = .empty,
    /// What the frame is cleared to: its own color, or that of the boxes
    /// that cover all of it before anything else is drawn.
    clear: types.Color = .{},
    scale: f32 = 1,
    /// The frame's pixels.
    w: f32 = 0,
    h: f32 = 0,
    source: usize = 0,
    /// Set while adding a box that the rounded corners of its clip cut: the
    /// clip, and what is between the corners.
    rounding: ?struct { free: Rect, clip: [5]f32 } = null,
    /// The first batch after the last barrier: none before it is joined.
    open: u32 = 0,
    top: Top = .{},

    pub fn deinit(q: *Quads, gpa: std.mem.Allocator) void {
        q.found.deinit(gpa);
        q.vertices.deinit(gpa);
        q.whole.deinit(gpa);
        q.top.tiles.deinit(gpa);
        q.instances.deinit(gpa);
        q.batches.deinit(gpa);
    }

    pub fn build(q: *Quads, gpa: std.mem.Allocator, instances: []const Instance, w: usize, h: usize, scale: f32, clear: types.Color) !void {
        q.found.clearRetainingCapacity();
        q.whole.clearRetainingCapacity();
        q.batches.clearRetainingCapacity();
        q.scale = scale;
        q.w = @floatFromInt(w);
        q.h = @floatFromInt(h);
        q.clear = clear;
        q.open = 0;
        try q.top.reset(gpa, w, h, scale);
        var start: usize = 0;
        while (start < instances.len and q.covers(&instances[start])) : (start += 1) {
            const c = instances[start].color;
            q.clear = .{ .r = c[0], .g = c[1], .b = c[2], .a = 1 };
        }
        for (instances[start..], start..) |*i, at| {
            q.source = at;
            try q.add(gpa, i);
        }
        try q.arrange(gpa, instances);
    }

    /// Puts what each batch draws together, in the order it was added.
    fn arrange(q: *Quads, gpa: std.mem.Allocator, instances: []const Instance) !void {
        var quads: usize = 0;
        var whole: usize = 0;
        for (q.batches.items) |*b| {
            const total = if (b.program == .full) &whole else &quads;
            b.first = total.*;
            total.* += b.count;
            // Counted again below, as each finds its place.
            b.count = 0;
        }
        try q.vertices.resize(gpa, quads);
        for (q.found.items) |*one| {
            const b = &q.batches.items[one.batch];
            one.corners(b.program, &q.vertices.items[b.next()]);
        }
        try q.instances.resize(gpa, whole);
        for (q.whole.items) |one| q.instances.items[q.batches.items[one[0]].next()] = instances[one[1]];
    }

    /// The batches made of instances [first, first + count). A range ends
    /// only at a barrier, which no batch crosses.
    pub fn range(q: *const Quads, first: usize, count: usize) []const Batch {
        const lower = std.sort.lowerBound(Batch, q.batches.items, first, order);
        const upper = std.sort.lowerBound(Batch, q.batches.items, first + count, order);
        return q.batches.items[lower..upper];
    }

    fn order(source: usize, b: Batch) std.math.Order {
        return std.math.order(source, b.source);
    }

    fn covers(q: *const Quads, i: *const Instance) bool {
        if (i.kind != Kind.quad or i.color[3] != 1 or i.radius != 0 or !plain(i) or i.clip_round != 0 or bordered(i)) return false;
        const s = q.scale;
        return i.rect[0] <= 0 and i.rect[1] <= 0 and (i.rect[0] + i.rect[2]) * s >= q.w and (i.rect[1] + i.rect[3]) * s >= q.h and
            i.clip[0] <= 0 and i.clip[1] <= 0 and i.clip[2] * s >= q.w and i.clip[3] * s >= q.h;
    }

    fn add(q: *Quads, gpa: std.mem.Allocator, i: *const Instance) !void {
        if (i.kind == Kind.glass or i.kind == Kind.layer_begin or i.kind == Kind.layer_end or i.kind == Kind.layer_composite) {
            q.open = @intCast(q.batches.items.len);
            try q.entire(gpa, i);
            q.open = @intCast(q.batches.items.len);
            return;
        }
        if (!plain(i)) return q.entire(gpa, i);
        const is_box = i.kind == Kind.quad;
        const border = is_box and bordered(i);
        if (i.color[3] == 0 and !border) return;
        const bounds = drawn(i);
        const s = q.scale;
        // The pixels whose middles the clip lets through.
        const shown: Rect = .{
            @max(0, @ceil(i.clip[0] * s - 0.5)) / s,        @max(0, @ceil(i.clip[1] * s - 0.5)) / s,
            @min(q.w, @floor(i.clip[2] * s - 0.5) + 1) / s, @min(q.h, @floor(i.clip[3] * s - 0.5) + 1) / s,
        };
        if (empty(meet(bounds, shown))) return;
        // The frame's edges cut a quad by themselves.
        const far = 1e9;
        const inside = within(bounds, .{
            if (shown[0] == 0) -far else @min(shown[0], i.clip[0]),
            if (shown[1] == 0) -far else @min(shown[1], i.clip[1]),
            if (shown[2] * s == q.w) far else @max(shown[2], i.clip[2]),
            if (shown[3] * s == q.h) far else @max(shown[3], i.clip[3]),
        });
        // A pixel's middle right on the clip's edge is in or out as the GPU
        // rounds it: shader.glsl decides.
        if (!inside) for (i.clip) |edge| {
            const from_middle = @abs(@mod(edge * s, 1) - 0.5);
            if (from_middle < 1.0 / 64.0) return q.entire(gpa, i);
        };
        q.rounding = null;
        if (i.clip_round != 0) {
            // Where the clip's corners end, if its edges are whole pixels'.
            const free = q.pixels(inset(i.clip, @abs(gpu.clipCorners(i.clip_round).radius) * 1.53 + 1 / s));
            const crosses = !within(bounds, free);
            if (crosses and !std.meta.eql(q.pixels(i.clip), i.clip)) return q.entire(gpa, i);
            if (crosses and cornered(bounds, free)) {
                if (!is_box or empty(free)) return q.entire(gpa, i);
                q.rounding = .{ .free = free, .clip = i.clip ++ .{i.clip_round} };
            }
        }
        if (!is_box) {
            if (!inside) return q.entire(gpa, i);
            return switch (@as(u8, @intFromFloat(i.kind))) {
                1 => q.glyph(gpa, i, bounds),
                2 => q.shadow(gpa, i),
                6 => q.line(gpa, i),
                else => q.triangle(gpa, i),
            };
        }
        const cut = if (inside) bounds else meet(bounds, shown);
        // Away from its edges, corners and border a box is one color: `x`
        // and `y` are where its corners and edges end, on whole pixels.
        const r = @min(@abs(i.radius), @min(i.rect[2], i.rect[3]) * 0.5);
        const edge = (if (border) i.border_width * 1.1 else 0) + r * 0.01 + 1 / s;
        const outer = q.pixels(inset(bounds, if (r == 0 and !border and within(bounds, q.pixels(bounds))) 0 else edge));
        const inner = q.pixels(inset(bounds, edge + r * 1.1));
        if (empty(inner) or area(meet(inner, shown)) * s * s < split_pixels) return q.box(gpa, i, cut);
        const x = [4]f32{ outer[0], inner[0], inner[2], outer[2] };
        const y = [4]f32{ outer[1], inner[1], inner[3], outer[3] };
        // Before the edges, which would keep them from an earlier batch, and
        // the largest first.
        if (i.color[3] > 0) for ([_]Rect{ .{ x[0], y[1], x[3], y[2] }, .{ x[1], y[0], x[2], y[1] }, .{ x[1], y[2], x[2], y[3] } }) |plate| {
            const at = meet(plate, cut);
            if (empty(at)) continue;
            if (area(at) * s * s < flat_pixels and !q.joins(.flat, at)) {
                try q.box(gpa, i, at);
            } else {
                try q.part(gpa, .flat, .{ .at = at, .color = bytes(i.color), .shape = i.rect, .more = bytes(i.border_color), .misc = .{ i.radius, i.border_width, Kind.quad }, .opacity = .{ i.color[3], i.border_color[3] } });
            }
        };
        try q.box(gpa, i, meet(cut, .{ bounds[0], bounds[1], bounds[2], y[0] }));
        try q.box(gpa, i, meet(cut, .{ bounds[0], y[0], x[0], y[3] }));
        try q.box(gpa, i, meet(cut, .{ x[3], y[0], bounds[2], y[3] }));
        try q.box(gpa, i, meet(cut, .{ bounds[0], y[3], bounds[2], bounds[3] }));
        for ([_]Rect{
            .{ x[0], y[0], x[1], y[1] }, .{ x[2], y[0], x[3], y[1] },
            .{ x[0], y[2], x[1], y[3] }, .{ x[2], y[2], x[3], y[3] },
        }) |corner| try q.box(gpa, i, meet(cut, corner));
    }

    /// The whole pixels in `a`.
    fn pixels(q: *const Quads, a: Rect) Rect {
        const s = q.scale;
        return .{ @ceil(a[0] * s) / s, @ceil(a[1] * s) / s, @floor(a[2] * s) / s, @floor(a[3] * s) / s };
    }

    /// `i` as shader.glsl draws it.
    fn entire(q: *Quads, gpa: std.mem.Allocator, i: *const Instance) !void {
        // A transform moves it, and other kinds reach further.
        const anywhere = i.kind != Kind.text and i.kind != Kind.quad and i.kind != Kind.segment and i.kind != Kind.triangle and i.kind != Kind.shadow;
        const at: Rect = if (anywhere or !still(i)) .{ 0, 0, q.w / q.scale, q.h / q.scale } else drawn(i);
        try q.whole.append(gpa, .{ try q.batch(gpa, .full, at), @intCast(q.source) });
    }

    /// The part `at` of the box `i`.
    fn box(q: *Quads, gpa: std.mem.Allocator, i: *const Instance, at: Rect) !void {
        try q.part(gpa, .box, .{ .at = at, .color = bytes(i.color), .shape = i.rect, .more = bytes(i.border_color), .misc = .{ i.radius, i.border_width, Kind.quad }, .opacity = .{ i.color[3], i.border_color[3] } });
    }

    /// `one`, of a box, less what the corners of a clip cut: that is `rounded`.
    fn part(q: *Quads, gpa: std.mem.Allocator, program: Program, one: Quad) !void {
        const at = one.at;
        if (empty(at)) return;
        const rounding = q.rounding orelse return q.quad(gpa, program, one, at);
        const free = rounding.free;
        if (!cornered(at, free)) return q.quad(gpa, program, one, at);
        const x = [4]f32{ at[0], std.math.clamp(free[0], at[0], at[2]), std.math.clamp(free[2], at[0], at[2]), at[2] };
        const y = [4]f32{ at[1], std.math.clamp(free[1], at[1], at[3]), std.math.clamp(free[3], at[1], at[3]), at[3] };
        for (0..3) |row| for (0..3) |column| {
            var piece = one;
            piece.at = .{ x[column], y[row], x[column + 1], y[row + 1] };
            if (empty(piece.at)) continue;
            try q.quad(gpa, if (row != 1 and column != 1) .rounded else program, piece, piece.at);
        };
    }

    fn shadow(q: *Quads, gpa: std.mem.Allocator, i: *const Instance) !void {
        const at = drawn(i);
        try q.quad(gpa, .shadow, .{ .at = at, .color = bytes(i.color), .shape = i.rect, .misc = .{ i.radius, i.border_width, Kind.shadow }, .opacity = .{ i.color[3], 0 } }, at);
    }

    fn glyph(q: *Quads, gpa: std.mem.Allocator, i: *const Instance, at: Rect) !void {
        try q.quad(gpa, .glyph, .{ .at = at, .color = bytes(i.color), .shape = i.uv, .misc = .{ 0, 0, Kind.text }, .opacity = .{ i.color[3], 0 } }, at);
    }

    fn line(q: *Quads, gpa: std.mem.Allocator, i: *const Instance) !void {
        try q.quad(gpa, .shape, .{ .at = undefined, .color = bytes(i.color), .shape = i.uv, .misc = .{ 0, i.border_width, Kind.segment }, .opacity = .{ i.color[3], 0 } }, drawn(i));
    }

    /// Its third point is no color: it takes the place of a radius and border
    /// it has not. Which edges are smooth is a small whole number.
    fn triangle(q: *Quads, gpa: std.mem.Allocator, i: *const Instance) !void {
        const p = i.border_color;
        const smooth: u8 = @intFromFloat(std.math.clamp(p[2], 0, 7));
        try q.quad(gpa, .shape, .{ .at = undefined, .color = bytes(i.color), .shape = i.uv, .more = .{ smooth, 0, 0, 0 }, .misc = .{ p[0], p[1], Kind.triangle }, .opacity = .{ i.color[3], 0 } }, drawn(i));
    }

    /// `one` of `program`, which draws within `at`.
    fn quad(q: *Quads, gpa: std.mem.Allocator, program: Program, one: Quad, at: Rect) !void {
        const made = try q.found.addOne(gpa);
        made.* = one;
        made.batch = try q.batch(gpa, program, at);
    }

    /// The batch for one more of `program`, drawn within `at`: the first that
    /// is not before any other that draws there.
    fn batch(q: *Quads, gpa: std.mem.Allocator, program: Program, at: Rect) !u32 {
        const span = q.top.span(at);
        const found = q.find(program, span) orelse new: {
            try q.batches.append(gpa, .{ .program = program, .source = q.source, .clip = q.clipOf(program) });
            break :new @as(u32, @intCast(q.batches.items.len - 1));
        };
        q.batches.items[found].count += 1;
        q.top.raise(span, found + 1);
        return found;
    }

    fn clipOf(q: *const Quads, program: Program) [5]f32 {
        return if (program == .rounded) q.rounding.?.clip else no_clip;
    }

    fn joins(q: *const Quads, program: Program, at: Rect) bool {
        return q.find(program, q.top.span(at)) != null;
    }

    fn find(q: *const Quads, program: Program, span: Top.Span) ?u32 {
        const clip = q.clipOf(program);
        const under = q.top.highest(span);
        // The top one itself, if it is of `program`: what joins it is drawn over it.
        const from = @max(q.open, under -| 1);
        for (q.batches.items[from..], from..) |b, n| if (b.program == program and std.meta.eql(b.clip, clip)) return @intCast(n);
        return null;
    }
};

/// For each square of the frame the last batch that draws in it, counted from
/// 1; 0 where none does.
const Top = struct {
    tiles: std.ArrayList(u32) = .empty,
    columns: usize = 0,
    rows: usize = 0,
    /// Tiles a point.
    density: f32 = 1,

    /// Columns and rows, from and to.
    const Span = struct { x0: usize, y0: usize, x1: usize, y1: usize };

    fn reset(t: *Top, gpa: std.mem.Allocator, w: usize, h: usize, scale: f32) !void {
        t.columns = w / tile + 1;
        t.rows = h / tile + 1;
        t.density = scale / tile;
        try t.tiles.resize(gpa, t.columns * t.rows);
        @memset(t.tiles.items, 0);
    }

    /// The tiles `at` lies in, and the pixel around it that rounding may reach.
    fn span(t: *const Top, at: Rect) Span {
        const margin = 1.0 / @as(f32, tile);
        const k = t.density;
        return .{
            .x0 = index(at[0] * k - margin, t.columns),
            .y0 = index(at[1] * k - margin, t.rows),
            .x1 = index(at[2] * k + margin, t.columns) + 1,
            .y1 = index(at[3] * k + margin, t.rows) + 1,
        };
    }

    fn index(v: f32, count: usize) usize {
        return @intFromFloat(std.math.clamp(v, 0, @as(f32, @floatFromInt(count - 1))));
    }

    fn row(t: *const Top, s: Span, y: usize) []u32 {
        return t.tiles.items[y * t.columns + s.x0 .. y * t.columns + s.x1];
    }

    fn highest(t: *const Top, s: Span) u32 {
        var most: u32 = 0;
        for (s.y0..s.y1) |y| for (t.row(s, y)) |v| {
            most = @max(most, v);
        };
        return most;
    }

    fn raise(t: *Top, s: Span, to: u32) void {
        for (s.y0..s.y1) |y| @memset(t.row(s, y), to);
    }
};

/// Of a `standard` color, which needs no clamping: that took as long again.
fn bytes(color: [4]f32) [4]u8 {
    var of: [4]u8 = undefined;
    for (&of, color) |*b, v| b.* = @intFromFloat(v * 255 + 0.5);
    return of;
}

/// Whether bytes can tell the color: no brighter than white, as some are for
/// a display with more range.
fn standard(color: [4]f32) bool {
    for (color) |v| if (!(v >= -0.001 and v <= 1.001)) return false;
    return true;
}

/// x0, y0, x1, y1, in points.
const Rect = [4]f32;

fn meet(a: Rect, b: Rect) Rect {
    return .{ @max(a[0], b[0]), @max(a[1], b[1]), @min(a[2], b[2]), @min(a[3], b[3]) };
}

fn empty(a: Rect) bool {
    return !(a[0] < a[2] and a[1] < a[3]);
}

fn area(a: Rect) f32 {
    return if (empty(a)) 0 else (a[2] - a[0]) * (a[3] - a[1]);
}

fn within(a: Rect, b: Rect) bool {
    return a[0] >= b[0] and a[1] >= b[1] and a[2] <= b[2] and a[3] <= b[3];
}

fn inset(a: Rect, by: f32) Rect {
    return .{ a[0] + by, a[1] + by, a[2] - by, a[3] - by };
}

/// Whether `a` reaches past two sides of `free` that meet: into a corner.
fn cornered(a: Rect, free: Rect) bool {
    return (a[0] < free[0] or a[2] > free[2]) and (a[1] < free[1] or a[3] > free[3]);
}

fn bordered(i: *const Instance) bool {
    return i.border_width > 0 and i.border_color[3] > 0;
}

/// Whether shader_quick.glsl can draw `i`: a box, shadow, glyph, line or triangle
/// where it is, without dashes, gradients, fades, motion or transforms.
fn plain(i: *const Instance) bool {
    if (!still(i) or !standard(i.color)) return false;
    if (i.kind == Kind.quad) return standard(i.border_color) and i.uv[0] <= 0.5 and i.uv[1] <= 0.5;
    if (i.kind == Kind.text) return i.border_width <= 0;
    if (i.kind == Kind.segment) return i.border_color[0] <= 0 or i.border_color[1] <= 0;
    return i.kind == Kind.triangle or i.kind == Kind.shadow;
}

fn still(i: *const Instance) bool {
    if (i.xf[0] != 0 or i.xf[1] != 0 or i.pulse[0] > 0 or i.turn[0] != 0 or gpu.hasMatrix(i)) return false;
    for (i.vel[0..3]) |v| if (v != 0) return false;
    return true;
}

/// Where a box, shadow, glyph, line or triangle that stands still may draw.
fn drawn(i: *const Instance) Rect {
    if (i.kind == Kind.segment) {
        const e = (i.border_width * 0.5 + 1) * std.math.sqrt2;
        return .{ @min(i.uv[0], i.uv[2]) - e, @min(i.uv[1], i.uv[3]) - e, @max(i.uv[0], i.uv[2]) + e, @max(i.uv[1], i.uv[3]) + e };
    }
    if (i.kind == Kind.shadow) {
        const grow = i.border_width * 3;
        return .{ i.rect[0] - grow, i.rect[1] - grow, i.rect[0] - grow + (i.rect[2] + 2 * grow), i.rect[1] - grow + (i.rect[3] + 2 * grow) };
    }
    if (i.kind == Kind.triangle) {
        const p = i.border_color;
        return .{ @min(p[0], @min(i.uv[0], i.uv[2])), @min(p[1], @min(i.uv[1], i.uv[3])), @max(p[0], @max(i.uv[0], i.uv[2])), @max(p[1], @max(i.uv[1], i.uv[3])) };
    }
    return .{ i.rect[0], i.rect[1], i.rect[0] + i.rect[2], i.rect[1] + i.rect[3] };
}
