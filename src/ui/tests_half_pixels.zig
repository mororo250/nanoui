//! Sides and clips through a pixel's middle: the CPU renderer draws the
//! pixels the GPUs do. A shape's own left or top side holds that middle and
//! its right or bottom side does not; a clip holds it on every side, as the
//! shaders' `discard` does.
const std = @import("std");
const testing = std.testing;
const gpu = @import("gpu.zig");
const raster = @import("raster.zig");

/// The pixels of a `w` × `h` frame that `instances` drew over black.
fn drawn(comptime w: usize, comptime h: usize, instances: []const gpu.Instance, scale: f32) [h][w]bool {
    var bytes: [w * h * 4]u8 align(4) = undefined;
    raster.draw(.{ .bytes = &bytes, .width = w, .height = h }, instances, .{ .pixels = &.{}, .size = 0 }, .{}, scale, .black);
    var out: [h][w]bool = undefined;
    for (0..h) |y| for (0..w) |x| {
        out[y][x] = bytes[(y * w + x) * 4 + 2] != 0;
    };
    return out;
}

/// Pixels [x0, x1) × [y0, y1).
fn only(comptime w: usize, comptime h: usize, x0: usize, y0: usize, x1: usize, y1: usize) [h][w]bool {
    var out: [h][w]bool = undefined;
    for (0..h) |y| for (0..w) |x| {
        out[y][x] = x >= x0 and x < x1 and y >= y0 and y < y1;
    };
    return out;
}

const red = [4]f32{ 1, 0, 0, 1 };

fn triangle(a: [2]f32, b: [2]f32, c: [2]f32) gpu.Instance {
    return .{
        .rect = .{ @min(a[0], b[0], c[0]), @min(a[1], b[1], c[1]), @max(a[0], b[0], c[0]) - @min(a[0], b[0], c[0]), @max(a[1], b[1], c[1]) - @min(a[1], b[1], c[1]) },
        .color = red,
        .uv = .{ a[0], a[1], b[0], b[1] },
        .border_color = .{ c[0], c[1], 0, 0 },
        .kind = gpu.Kind.triangle,
    };
}

test "two triangles meeting at a side through pixel middles leave no column or row out" {
    const across = [_]gpu.Instance{ triangle(.{ 1, 0 }, .{ 4.5, 0 }, .{ 4.5, 4 }), triangle(.{ 4.5, 0 }, .{ 8, 4 }, .{ 4.5, 4 }) };
    for (drawn(10, 4, &across, 1)) |row| try testing.expect(row[4]);
    const down = [_]gpu.Instance{ triangle(.{ 0, 1 }, .{ 0, 4.5 }, .{ 4, 4.5 }), triangle(.{ 0, 4.5 }, .{ 4, 8 }, .{ 4, 4.5 }) };
    try testing.expect(drawn(4, 10, &down, 1)[4][1]);
}

test "a box's sides through pixel middles hold the left and top ones" {
    for ([_]f32{ 1, 2 }) |scale| {
        const half = 0.5 / scale;
        const box = [_]gpu.Instance{.{ .rect = .{ 1 + half, 1 + half, 3, 3 }, .color = red }};
        const s: usize = @intFromFloat(scale);
        try testing.expectEqual(only(12, 12, s, s, 4 * s, 4 * s), drawn(12, 12, &box, scale));
    }
}

test "a clip's sides through pixel middles hold them all" {
    const box = [_]gpu.Instance{.{ .rect = .{ 0, 0, 8, 8 }, .color = red, .clip = .{ 1.5, 2.5, 4.5, 5.5 } }};
    try testing.expectEqual(only(8, 8, 1, 2, 5, 6), drawn(8, 8, &box, 1));
}
