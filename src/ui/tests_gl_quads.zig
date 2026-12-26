//! What gl_quads.zig makes of a frame, without a GPU: how few draws it
//! takes, that they keep the frame's order, and what they leave out.
//! tests_opengl.zig compares the pixels.
const std = @import("std");
const testing = std.testing;
const gpu = @import("gpu.zig");
const gl_quads = @import("gl_quads.zig");
const Quads = gl_quads.Quads;
const Instance = gpu.Instance;
const Kind = gpu.Kind;

fn build(q: *Quads, instances: []const Instance) !void {
    try q.build(testing.allocator, instances, 800, 600, 1, .{ .r = 1, .g = 1, .b = 1, .a = 1 });
}

/// A node of a graph: a card and its border, an icon, a name, a port.
fn card(x: f32, y: f32) [5]Instance {
    const at: [4]f32 = .{ x, y, 90, 70 };
    return .{
        .{ .rect = at, .color = .{ 0.2, 0.2, 0.2, 1 }, .radius = 8 },
        .{ .rect = at, .color = .{ 0, 0, 0, 0 }, .border_color = .{ 1, 1, 1, 1 }, .border_width = 1, .radius = 8 },
        .{ .rect = .{ x + 8, y + 8, 10, 10 }, .color = .{ 1, 1, 1, 1 }, .uv = .{ x + 9, y + 9, x + 17, y + 17 }, .border_width = 1, .kind = Kind.segment },
        .{ .rect = .{ x + 30, y + 8, 7, 9 }, .color = .{ 1, 1, 1, 1 }, .uv = .{ 0, 0, 0.1, 0.1 }, .kind = Kind.text },
        .{ .rect = .{ x - 4, y + 40, 8, 8 }, .color = .{ 1, 0, 0, 1 }, .radius = 4 },
    };
}

test "a graph of many cards takes as few draws as one card" {
    var q: Quads = .{};
    defer q.deinit(testing.allocator);
    try build(&q, &card(20, 20));
    try testing.expectEqual(4, q.batches.items.len);
    var graph: std.ArrayList(Instance) = .empty;
    defer graph.deinit(testing.allocator);
    for (0..5) |row| for (0..6) |column| {
        const x: f32 = @floatFromInt(20 + column * 120);
        try graph.appendSlice(testing.allocator, &card(x, @floatFromInt(20 + row * 100)));
    };
    try build(&q, graph.items);
    const programs = [_]gl_quads.Program{ .flat, .box, .shape, .glyph };
    try testing.expectEqual(programs.len, q.batches.items.len);
    for (programs, q.batches.items) |program, b| try testing.expectEqual(program, b.program);
    // One on top of another cannot share its draws.
    try graph.appendSlice(testing.allocator, &card(50, 40));
    try build(&q, graph.items);
    try testing.expectEqual(2 * programs.len, q.batches.items.len);
}

test "what overlaps is drawn in the frame's order" {
    const gpa = testing.allocator;
    var random: std.Random.DefaultPrng = .init(7);
    const some = random.random();
    var q: Quads = .{};
    defer q.deinit(gpa);
    var instances: [400]Instance = undefined;
    for (&instances, 0..) |*i, n| {
        const x = some.float(f32) * 700;
        const y = some.float(f32) * 500;
        const w = 4 + some.float(f32) * 90;
        const h = 4 + some.float(f32) * 90;
        // Its number, to tell whose a quad is.
        i.* = .{ .rect = .{ x, y, w, h }, .color = .{ @floatFromInt(n), 0, 0, 1 }, .radius = 5 };
        switch (some.uintLessThan(u8, 5)) {
            0 => i.kind = Kind.text,
            1 => {
                i.kind = Kind.triangle;
                i.uv = .{ x, y, x + w, y };
                i.border_color = .{ x, y + h, 7, 0 };
            },
            // Turned, for shader.glsl.
            2 => i.xf = .{ 0.3, 0, x, y },
            else => {},
        }
    }
    try build(&q, &instances);
    var drawn: std.ArrayList(struct { source: usize, at: [4]f32 }) = .empty;
    defer drawn.deinit(gpa);
    for (q.batches.items) |b| for (b.first..b.first + b.count) |n| {
        if (b.program == .full) {
            // Anywhere: it is turned.
            try drawn.append(gpa, .{ .source = @intFromFloat(q.instances.items[n].color[0]), .at = .{ 0, 0, 800, 600 } });
            continue;
        }
        const first = q.vertices.items[q.indices.items[n][0]];
        const last = q.vertices.items[q.indices.items[n][5]];
        const right = q.vertices.items[q.indices.items[n][1]];
        try drawn.append(gpa, .{ .source = @intFromFloat(first.color[0]), .at = .{ first.at[0], first.at[1], @max(last.at[0], right.at[0]), last.at[1] } });
    };
    try testing.expect(drawn.items.len >= instances.len);
    var overlaps: usize = 0;
    for (drawn.items, 0..) |under, n| for (drawn.items[n + 1 ..]) |over| {
        if (under.at[0] >= over.at[2] or over.at[0] >= under.at[2] or under.at[1] >= over.at[3] or over.at[1] >= under.at[3]) continue;
        overlaps += 1;
        if (under.source > over.source) {
            std.debug.print("{d} is drawn before {d}\n", .{ under.source, over.source });
            return error.OutOfOrder;
        }
    };
    try testing.expect(overlaps > 1000);
}

test "what shows nothing is not drawn" {
    var q: Quads = .{};
    defer q.deinit(testing.allocator);
    const clear: [4]f32 = .{ 0, 0, 0, 0 };
    try build(&q, &.{
        .{ .rect = .{ 10, 10, 200, 100 }, .color = clear, .radius = 6 },
        .{ .rect = .{ 10, 10, 9, 9 }, .color = clear, .kind = Kind.text },
        .{ .rect = .{ 900, 10, 50, 50 }, .color = .{ 1, 1, 1, 1 } },
        .{ .rect = .{ 10, 10, 50, 50 }, .color = .{ 1, 1, 1, 1 }, .clip = .{ 100, 100, 200, 200 } },
    });
    try testing.expectEqual(0, q.batches.items.len);
    // Of a border only its edge: not the 200 by 100 pixels within it.
    try build(&q, &.{.{ .rect = .{ 10, 10, 200, 100 }, .color = clear, .border_color = .{ 1, 1, 1, 1 }, .border_width = 1, .radius = 6 }});
    try testing.expectEqual(1, q.batches.items.len);
    try testing.expectEqual(gl_quads.Program.box, q.batches.items[0].program);
    var pixels: f32 = 0;
    for (q.indices.items) |six| {
        const a = q.vertices.items[six[0]].at;
        const b = q.vertices.items[six[5]].at;
        pixels += (b[0] - a[0]) * (b[1] - a[1]);
    }
    // Three pixels along each side, and a corner of nine.
    try testing.expectEqual(3 * 2 * (200 - 18 + 100 - 18) + 4 * 9 * 9, pixels);
}

test "backgrounds under everything are the color the frame is cleared to" {
    var q: Quads = .{};
    defer q.deinit(testing.allocator);
    const whole: Instance = .{ .rect = .{ 0, 0, 800, 600 }, .color = .{ 0.1, 0.1, 0.1, 1 } };
    var second = whole;
    second.color = .{ 0.4, 0.3, 0.2, 1 };
    var thin = whole;
    thin.color[3] = 0.5;
    try build(&q, &.{ whole, second });
    try testing.expectEqual(0, q.batches.items.len);
    try testing.expectEqual(@as(f32, 0.4), q.clear.r);
    // One that is see-through, rounded, clipped or short of an edge is not.
    var rounded = whole;
    rounded.radius = 4;
    var clipped = whole;
    clipped.clip = .{ 0, 0, 800, 500 };
    var short = whole;
    short.rect[2] = 799;
    for ([_]Instance{ thin, rounded, clipped, short }) |i| {
        try build(&q, &.{i});
        try testing.expectEqual(@as(f32, 1), q.clear.r);
        try testing.expect(q.batches.items.len > 0);
    }
}

test "glass and layers divide the draws, and a range has its own" {
    var q: Quads = .{};
    defer q.deinit(testing.allocator);
    const box: Instance = .{ .rect = .{ 10, 10, 20, 20 }, .color = .{ 1, 1, 1, 1 }, .radius = 3 };
    var far = box;
    far.rect[0] = 400;
    var begin = box;
    begin.kind = Kind.layer_begin;
    var end = box;
    end.kind = Kind.layer_end;
    var pane = box;
    pane.kind = Kind.glass;
    try build(&q, &.{ box, begin, far, end, pane, far });
    for ([_][2]usize{ .{ 0, 1 }, .{ 2, 1 }, .{ 5, 1 } }) |range| {
        const own = q.range(range[0], range[1]);
        try testing.expectEqual(1, own.len);
        try testing.expectEqual(gl_quads.Program.box, own[0].program);
        try testing.expectEqual(1, own[0].count);
    }
    for ([_]usize{ 1, 3, 4 }, [_]f32{ Kind.layer_begin, Kind.layer_end, Kind.glass }) |at, kind| {
        const own = q.range(at, 1);
        try testing.expectEqual(1, own.len);
        try testing.expectEqual(kind, q.instances.items[own[0].first].kind);
    }
}

test "a driver that draws on the CPU, or that is not named, has its draws batched" {
    const drawsOnCpu = @import("opengl.zig").Renderer.drawsOnCpu;
    for ([_][]const u8{
        "ANGLE (Google, Vulkan 1.3.0 (SwiftShader Device (Subzero) (0x0000C0DE)), SwiftShader driver)",
        "llvmpipe, or similar",
        "softpipe",
        "Software Rasterizer",
        "Apple Software Renderer",
        "ANGLE (Microsoft, Microsoft Basic Render Driver Direct3D11 vs_5_0 ps_5_0, D3D11)",
        // What browsers say that tell nothing.
        "",
        "Mozilla",
        "Generic Renderer",
        "WebKit WebGL",
    }) |name| {
        errdefer std.log.err("{s}", .{name});
        try testing.expect(drawsOnCpu(name));
    }
    for ([_][]const u8{ "ANGLE (AMD, AMD Radeon Graphics (radeonsi renoir ACO), OpenGL ES 3.2)", "ANGLE (NVIDIA, NVIDIA GeForce RTX 3060 Direct3D11 vs_5_0 ps_5_0, D3D11)", "ANGLE (Intel, Mesa Intel(R) UHD Graphics 620 (KBL GT2), OpenGL 4.6)", "ANGLE (Apple, ANGLE Metal Renderer: Apple M1, Unspecified Version)", "GeForce GTX 980, or similar", "Radeon R9 200 Series, or similar", "Intel(R) HD Graphics, or similar", "Mali-G78", "Adreno (TM) 640", "Apple GPU" }) |name| {
        errdefer std.log.err("{s}", .{name});
        try testing.expect(!drawsOnCpu(name));
    }
}
