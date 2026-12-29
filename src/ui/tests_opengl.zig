//! The OpenGL renderer against the CPU renderer, in an OpenGL context
//! without a window (EGL's surfaceless platform, as Mesa has it): the
//! widgets, glass and canvas scenes drawn by both must come out the same, to
//! rounding; with OpenGL 3.3, and with OpenGL ES 3 as Android draws (on
//! Android too, its driver's, in a tiny pbuffer's context). Skipped where
//! there is no EGL, or no such OpenGL.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");
const gl = @import("gl.zig");
const gpu = @import("gpu.zig");
const raster = @import("raster.zig");
const Renderer = @import("opengl.zig").Renderer;

/// An OpenGL 3.3 core (or OpenGL ES 3) context with no surface, made current.
const Egl = struct {
    display: *anyopaque,
    context: *anyopaque,
    terminate: *const fn (*anyopaque) callconv(.c) u32,
    destroy: *const fn (*anyopaque, *anyopaque) callconv(.c) u32,

    fn init(es: bool) ?Egl {
        const android = @import("builtin").abi.isAndroid();
        const lib = std.c.dlopen(if (android) "libEGL.so" else "libEGL.so.1", .{ .NOW = true }) orelse return null;
        const getDisplay = sym(lib, *const fn (u32, ?*anyopaque, ?[*]const isize) callconv(.c) ?*anyopaque, "eglGetPlatformDisplay") orelse return null;
        const initialize = sym(lib, *const fn (*anyopaque, ?*i32, ?*i32) callconv(.c) u32, "eglInitialize") orelse return null;
        const bindApi = sym(lib, *const fn (u32) callconv(.c) u32, "eglBindAPI") orelse return null;
        const chooseConfig = sym(lib, *const fn (*anyopaque, [*]const i32, *?*anyopaque, i32, *i32) callconv(.c) u32, "eglChooseConfig") orelse return null;
        const createContext = sym(lib, *const fn (*anyopaque, ?*anyopaque, ?*anyopaque, [*]const i32) callconv(.c) ?*anyopaque, "eglCreateContext") orelse return null;
        const makeCurrent = sym(lib, *const fn (*anyopaque, ?*anyopaque, ?*anyopaque, ?*anyopaque) callconv(.c) u32, "eglMakeCurrent") orelse return null;
        const terminate = sym(lib, *const fn (*anyopaque) callconv(.c) u32, "eglTerminate") orelse return null;
        const destroy = sym(lib, *const fn (*anyopaque, *anyopaque) callconv(.c) u32, "eglDestroyContext") orelse return null;
        const createPbuffer = sym(lib, *const fn (*anyopaque, ?*anyopaque, [*]const i32) callconv(.c) ?*anyopaque, "eglCreatePbufferSurface") orelse return null;

        // Android's EGL has no surfaceless platform: its own, the default display.
        const surfaceless_mesa = 0x31DD;
        const platform_android = 0x3141;
        if (android and !es) return null;
        const display = getDisplay(if (android) platform_android else surfaceless_mesa, null, null) orelse return null;
        if (initialize(display, null, null) == 0) return null;
        // EGL_OPENGL_ES_API, EGL_OPENGL_API.
        if (bindApi(if (es) 0x30A0 else 0x30A2) == 0) return null;
        // EGL_SURFACE_TYPE pbuffer, EGL_RENDERABLE_TYPE OpenGL ES 3 or OpenGL, EGL_NONE.
        const config_attribs = [_]i32{ 0x3033, 0x0001, 0x3040, if (es) 0x0040 else 0x0008, 0x3038 };
        var config: ?*anyopaque = null;
        var n: i32 = 0;
        if (chooseConfig(display, &config_attribs, &config, 1, &n) == 0 or n == 0) return null;
        // Version 3.3, the core profile, EGL_NONE; or OpenGL ES 3.
        const gl_attribs = [_]i32{ 0x3098, 3, 0x30FB, 3, 0x30FD, 0x1, 0x3038 };
        const es_attribs = [_]i32{ 0x3098, 3, 0x3038 };
        const context = createContext(display, config, null, if (es) &es_attribs else &gl_attribs) orelse return null;
        // Android's needs a surface to be current: one pixel's, never drawn.
        const pbuffer = if (android) createPbuffer(display, config, &[_]i32{ 0x3057, 1, 0x3056, 1, 0x3038 }) orelse return null else null;
        if (makeCurrent(display, pbuffer, pbuffer, context) == 0) return null;
        return .{ .display = display, .context = context, .terminate = terminate, .destroy = destroy };
    }

    fn sym(lib: *anyopaque, comptime T: type, name: [*:0]const u8) ?T {
        return @ptrCast(@alignCast(std.c.dlsym(lib, name) orelse return null));
    }

    fn deinit(e: Egl) void {
        _ = e.destroy(e.display, e.context);
        _ = e.terminate(e.display);
    }
};

const Limits = struct { mean: f64, worst: u8, off_in: usize };

/// Draws the Tester's last frame with OpenGL and with the CPU renderer,
/// and expects them within `limits`.
fn compare(t: *ui.Tester, limits: Limits, es: bool) !void {
    for ([_]bool{ false, true }) |batched| try compareDrawn(t, limits, es, batched);
}

fn compareDrawn(t: *ui.Tester, limits: Limits, es: bool, batched: bool) !void {
    const gpa = testing.allocator;
    var r = if (es) try Renderer.initEs() else try Renderer.init();
    defer r.deinit();
    if (batched) try r.batch();
    r.sync(t.text.atlas.mask(), t.text.atlas.generation, t.text.images.pictures(), t.text.images.generation);
    r.draw(t.instances.items, t.size, t.scale, t.theme.background, 0, t.ctx.time);
    const ours = try r.read(gpa);
    defer ours.deinit(gpa);
    const cpu = try t.render(gpa);
    defer cpu.deinit(gpa);
    try testing.expectEqual(cpu.width, ours.width);
    try testing.expectEqual(cpu.height, ours.height);
    var total: u64 = 0;
    var worst: u8 = 0;
    var off: usize = 0;
    for (ours.bytes, cpu.bytes) |a, b| {
        const d = if (a > b) a - b else b - a;
        total += d;
        worst = @max(worst, d);
        if (d > 8) off += 1;
    }
    const mean = @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(cpu.bytes.len));
    if (mean >= limits.mean or worst > limits.worst or off * limits.off_in >= cpu.bytes.len)
        std.debug.print("OpenGL{s} vs CPU: mean {d:.4}, worst {d}, {d} of {d} channels off\n", .{ if (es) " ES" else "", mean, worst, off, cpu.bytes.len });
    try testing.expect(mean < limits.mean);
    try testing.expect(worst <= limits.worst);
    // Edges may round differently; few channels more than 8 levels apart.
    try testing.expect(off * limits.off_in < cpu.bytes.len);
}

test "the OpenGL renderer draws what the CPU renderer draws" {
    const egl = Egl.init(false) orelse return error.SkipZigTest;
    defer egl.deinit();
    if (!gl.load()) return error.SkipZigTest;
    try scenes(false);
    try quickMatchesWhole(false);
    try colorsMatchWhole(false);
    try ordersOnce(false);
    try directMatchesCopied();
    try halfPixels(false);
}

test "the OpenGL ES renderer draws what the CPU renderer draws" {
    const egl = Egl.init(true) orelse return error.SkipZigTest;
    defer egl.deinit();
    if (!gl.loadEs()) return error.SkipZigTest;
    try scenes(true);
    try quickMatchesWhole(true);
    try colorsMatchWhole(true);
    try ordersOnce(true);
    try halfPixels(true);
}

/// Stands in for the driver's texture, to tell what goes up into it.
const Texture = struct {
    var texels: std.ArrayList(u8) = .empty;
    var side: usize = 0;
    var sent: usize = 0;

    fn bind(_: u32, _: u32) callconv(.c) void {}
    fn set(_: u32, _: u32, _: i32) callconv(.c) void {}
    fn store(_: u32, _: i32) callconv(.c) void {}
    fn names(_: i32, out: [*]u32) callconv(.c) void {
        out[0] = 1;
    }
    fn delete(_: i32, _: [*]const u32) callconv(.c) void {}

    fn image(_: u32, _: i32, _: i32, w: i32, h: i32, _: i32, _: u32, _: u32, data: ?*const anyopaque) callconv(.c) void {
        side = @intCast(w);
        texels.resize(testing.allocator, @intCast(w * h)) catch @panic("OOM");
        part(0, 0, 0, 0, w, h, 0, 0, data.?);
    }

    fn part(_: u32, _: i32, x: i32, y: i32, w: i32, h: i32, _: u32, _: u32, data: *const anyopaque) callconv(.c) void {
        const from: [*]const u8 = @ptrCast(data);
        const wide: usize = @intCast(w);
        for (0..@intCast(h)) |row| {
            const to = (@as(usize, @intCast(y)) + row) * side + @as(usize, @intCast(x));
            @memcpy(texels.items[to..][0..wide], from[row * wide ..][0..wide]);
        }
        sent += wide * @as(usize, @intCast(h));
    }
};

test "of the glyph atlas only the rows with new glyphs go up" {
    const before = gl.api;
    defer gl.api = before;
    gl.api.glPixelStorei = Texture.store;
    gl.api.glGenTextures = @ptrCast(&Texture.names);
    gl.api.glDeleteTextures = @ptrCast(&Texture.delete);
    gl.api.glBindTexture = Texture.bind;
    gl.api.glTexParameteri = Texture.set;
    gl.api.glTexImage2D = @ptrCast(&Texture.image);
    gl.api.glTexSubImage2D = Texture.part;
    defer Texture.texels.clearAndFree(testing.allocator);

    var atlas: @import("atlas_tt.zig").Atlas = .init(testing.allocator);
    defer atlas.deinit();
    var r: Renderer = .{ .quad = 0, .pane = 0, .down = 0, .blur = 0 };
    var sides: usize = 0;
    var small: usize = 0;
    for (0..700) |n| {
        const size: f32 = 8 + @as(f32, @floatFromInt(n)) / 16;
        const was = .{ atlas.size, atlas.resets };
        // More than one at times, and none.
        for (0..n % 3) |weight| try testing.expect(atlas.symbol("xmark", size, @intCast(weight)) != null);
        if (n == 650) atlas.reset();
        Texture.sent = 0;
        r.sync(atlas.mask(), atlas.generation, .{}, 0);
        try testing.expectEqualSlices(u8, atlas.pixels, Texture.texels.items);
        if (was[0] != atlas.size) sides += 1;
        if (n == 0 or !std.meta.eql(was, .{ atlas.size, atlas.resets })) continue;
        // Two shelves at most: the last one may have been filled up.
        try testing.expect(Texture.sent <= atlas.size * 2 * (2 * 63 + 2));
        if (n % 3 != 0) small += 1 else try testing.expectEqual(0, Texture.sent);
        // Another renderer, as after its context is lost, has none of it.
        if (n % 100 != 0) continue;
        var fresh: Renderer = .{ .quad = 0, .pane = 0, .down = 0, .blur = 0 };
        fresh.sync(atlas.mask(), atlas.generation, .{}, 0);
        try testing.expectEqualSlices(u8, atlas.pixels, Texture.texels.items);
    }
    try testing.expect(sides >= 1 and small > 400);
}

/// Each kind of instance the quick programs draw, over what they are cut by,
/// drawn by them and by shader.glsl alone: the same pixels.
fn quickMatchesWhole(es: bool) !void {
    const gpa = testing.allocator;
    var random: std.Random.DefaultPrng = .init(13);
    const some = random.random();
    var glyphs: [64 * 64]u8 = undefined;
    for (&glyphs, 0..) |*px, at| px.* = @truncate(at * 37 + at / 64 * 11);
    var r = if (es) try Renderer.initEs() else try Renderer.init();
    defer r.deinit();
    try r.batch();
    r.sync(.{ .pixels = &glyphs, .size = 64 }, 1, .{}, 0);
    const size: ui.Size = .{ .w = 320, .h = 240 };
    var instances: std.ArrayList(gpu.Instance) = .empty;
    defer instances.deinit(gpa);
    for ([_]f32{ 1, 1.5, 2 }) |scale| for ([_]f32{ gpu.Kind.quad, gpu.Kind.text, gpu.Kind.segment, gpu.Kind.triangle, gpu.Kind.shadow, -1 }) |only| {
        instances.clearRetainingCapacity();
        try instances.append(gpa, .{ .rect = .{ 0, 0, 320, 240 }, .color = .{ 0.1, 0.2, 0.3, 1 } });
        for (0..300) |_| try instances.append(gpa, anInstance(some, only));
        // Colors a byte can tell, or 300 roundings on top of each other show.
        for (instances.items) |*i| {
            for (&i.color) |*v| v.* = @round(v.* * 255) / 255;
            if (i.kind != gpu.Kind.triangle) for (&i.border_color) |*v| {
                v.* = @round(v.* * 255) / 255;
            };
        }
        var shots: [2]gpu.Pixels = undefined;
        for (&shots, [_]bool{ false, true }) |*shot, batched| {
            r.batched = batched;
            r.draw(instances.items, size, scale, .{ .r = 1, .g = 1, .b = 1, .a = 1 }, 0, 0);
            shot.* = try r.read(gpa);
        }
        defer for (shots) |shot| shot.deinit(gpa);
        var off: usize = 0;
        var worst: u8 = 0;
        for (shots[0].bytes, shots[1].bytes) |a, b| {
            if (a != b) off += 1;
            worst = @max(worst, if (a > b) a - b else b - a);
        }
        // A box drawn in parts has its edges rounded from other corners.
        const parts = only == gpu.Kind.quad or only < 0;
        const allowed = if (parts) shots[0].bytes.len / 500 else 0;
        if (off > allowed or worst > 1) std.debug.print("OpenGL{s}, kind {d} at {d}: {d} of {d} channels off, at worst {d}\n", .{ if (es) " ES" else "", only, scale, off, shots[0].bytes.len, worst });
        try testing.expect(off <= allowed and worst <= 1);
        // And they were drawn with the quick programs.
        try testing.expect(r.quads.vertices.items.len > 60);
    };
}

/// Any color, drawn once: its bytes are at most a level from what its floats
/// give. And one brighter than white is kept, for shader.glsl.
fn colorsMatchWhole(es: bool) !void {
    var random: std.Random.DefaultPrng = .init(5);
    const some = random.random();
    var r = if (es) try Renderer.initEs() else try Renderer.init();
    defer r.deinit();
    try r.batch();
    var instances: [600]gpu.Instance = undefined;
    for (&instances, 0..) |*i, n| {
        const x: f32 = @floatFromInt(n % 30 * 10);
        const y: f32 = @floatFromInt(n / 30 * 10);
        const kinds = [_]f32{ gpu.Kind.quad, gpu.Kind.triangle, gpu.Kind.segment };
        i.* = .{ .rect = .{ x, y, 9, 9 }, .color = undefined, .uv = .{ x + 1, y + 1, x + 8, y + 1 }, .border_width = 2, .kind = kinds[some.uintLessThan(usize, 3)] };
        for (&i.color) |*v| v.* = some.float(f32);
        if (n % 50 == 0) i.color = .{ 1.6, 0.8, 0.2, 0.5 };
        // As sums of floats come out.
        if (n % 50 == 1) i.color = .{ 1.0001, -0.0001, 1.0001, 1.0001 };
        if (i.kind == gpu.Kind.quad) i.uv = @splat(0);
        i.border_color = if (i.kind == gpu.Kind.triangle) .{ x + 8, y + 8.3, 7, 0 } else if (i.kind == gpu.Kind.quad) .{ some.float(f32), some.float(f32), 0.1, some.float(f32) } else @splat(0);
    }
    var shots: [2]gpu.Pixels = undefined;
    for (&shots, [_]bool{ false, true }) |*shot, batched| {
        r.batched = batched;
        r.draw(&instances, .{ .w = 300, .h = 200 }, 1, .{ .r = 0.3, .g = 0.6, .b = 0.9, .a = 1 }, 0, 0);
        shot.* = try r.read(testing.allocator);
    }
    defer for (shots) |shot| shot.deinit(testing.allocator);
    for (shots[0].bytes, shots[1].bytes) |a, b| try testing.expect(@max(a, b) - @min(a, b) <= 1);
    try testing.expect(r.quads.vertices.items.len >= 580);
}

/// The buffers hold nothing of an earlier frame, whose quads were more or
/// fewer, and their order is sent only for more than before.
fn ordersOnce(es: bool) !void {
    const Sent = struct {
        var before: @TypeOf(gl.api.glBufferData) = undefined;
        var orders: usize = 0;
        fn data(target: u32, size: isize, from: ?*const anyopaque, usage: u32) callconv(.c) void {
            if (target == gl.ELEMENT_ARRAY_BUFFER) orders += 1;
            before(target, size, from, usage);
        }
    };
    Sent.before = gl.api.glBufferData;
    Sent.orders = 0;
    gl.api.glBufferData = Sent.data;
    defer gl.api.glBufferData = Sent.before;
    var r = if (es) try Renderer.initEs() else try Renderer.init();
    defer r.deinit();
    try r.batch();
    const boxes = try testing.allocator.alloc(gpu.Instance, 20000);
    defer testing.allocator.free(boxes);
    for (boxes, 0..) |*box, n| box.* = .{ .rect = .{ @floatFromInt(n % 200), @floatFromInt(n / 200), 1, 1 }, .color = .{ @as(f32, @floatFromInt(n % 251)) / 255, @as(f32, @floatFromInt(n % 241)) / 255, 0, 1 } };
    for ([_]usize{ 10, 4000, 300, 20000, 20000, 7 }, [_]usize{ 1, 1, 1, 2, 2, 2 }) |count, orders| {
        r.draw(boxes[0..count], .{ .w = 200, .h = 100 }, 1, .white, 0, 0);
        try testing.expectEqual(orders, Sent.orders);
        const shot = try r.read(testing.allocator);
        defer shot.deinit(testing.allocator);
        for (0..200 * 100) |n| {
            const want: [4]u8 = if (n < count) .{ 0, @intCast(n % 241), @intCast(n % 251), 255 } else @splat(255);
            try testing.expectEqual(want, shot.bytes[n * 4 ..][0..4].*);
        }
    }
}

/// A box, glyph, line or triangle (`only` one kind, or any): of any size, on
/// whole pixels or between them, see-through or not, cut by a clip or not.
fn anInstance(some: std.Random, only: f32) gpu.Instance {
    const kinds = [_]f32{ gpu.Kind.quad, gpu.Kind.text, gpu.Kind.segment, gpu.Kind.triangle, gpu.Kind.shadow };
    const kind = if (only >= 0) only else kinds[some.uintLessThan(usize, kinds.len)];
    const whole = some.boolean();
    const At = struct {
        fn in(rng: std.Random, low: f32, high: f32, on_pixels: bool) f32 {
            const v = low + (high - low) * rng.float(f32);
            return if (on_pixels) @round(v) else v;
        }
    };
    const x = At.in(some, -30, 300, whole);
    const y = At.in(some, -30, 220, whole);
    const reach: f32 = if (some.uintLessThan(u8, 4) == 0) 260 else 40;
    const w = At.in(some, 1, reach, whole);
    const h = At.in(some, 1, reach, whole);
    var i: gpu.Instance = .{
        .rect = .{ x, y, w, h },
        .color = .{ some.float(f32), some.float(f32), some.float(f32), ([_]f32{ 0, 0.07, 0.5, 1, 1 })[some.uintLessThan(usize, 5)] },
        .kind = kind,
    };
    if (kind == gpu.Kind.quad) {
        i.radius = ([_]f32{ 0, 0, 3, 10, -6, 60, 7.3 })[some.uintLessThan(usize, 7)];
        i.border_width = ([_]f32{ 0, 1, 2, 0.6 })[some.uintLessThan(usize, 4)];
        i.border_color = .{ some.float(f32), some.float(f32), some.float(f32), ([_]f32{ 0, 0.4, 1 })[some.uintLessThan(usize, 3)] };
    } else if (kind == gpu.Kind.shadow) {
        i.radius = ([_]f32{ 0, 8, -6 })[some.uintLessThan(usize, 3)];
        i.border_width = ([_]f32{ 0.5, 1, 6 })[some.uintLessThan(usize, 3)];
    } else if (kind == gpu.Kind.text) {
        const u = some.float(f32) * 0.5;
        const v = some.float(f32) * 0.5;
        i.uv = .{ u, v, u + 0.4, v + 0.3 };
    } else {
        i.uv = .{ x, y + if (some.boolean()) h else 0, x + w, y + h * some.float(f32) };
        if (kind == gpu.Kind.segment) i.border_width = 0.4 + 4 * some.float(f32) else i.border_color = .{ x + w * some.float(f32), y + h, @floatFromInt(some.uintLessThan(u8, 8)), 0 };
    }
    switch (some.uintLessThan(u8, 6)) {
        0 => i.clip = .{ @round(x + w * 0.3), @round(y - 5), @round(x + w * 0.8), @round(y + h * 0.7) },
        1 => i.clip = .{ x + w * 0.31, y + h * 0.17, x + w + 9.3, y + h * 0.77 },
        2 => {
            i.clip = .{ @round(x - 4), @round(y - 4), @round(x + w * 0.9), @round(y + h + 40) };
            i.clip_round = gpu.clipRound(8, @intCast(some.uintLessThan(u8, 16)));
        },
        3 => {
            // A clip much as the box itself, as a card has for what is in it.
            i.clip = .{ @round(x), @round(y), @round(x + w), @round(y + h) };
            i.clip_round = gpu.clipRound(([_]f32{ 6, -9, 3 })[some.uintLessThan(usize, 3)], 15);
        },
        else => {},
    }
    return i;
}

/// `direct` draws into the target itself, to the pixels the copy would have;
/// but not with glass, which reads the frame.
fn directMatchesCopied() !void {
    const g = &gl.api;
    var r = try Renderer.init();
    defer r.deinit();
    var target: @TypeOf(r.frame) = .{};
    defer target.deinit();
    target.reserve(80, 60, true, gl.RGBA);
    const base: gpu.Instance = .{ .rect = .{ 0, 0, 80, 60 }, .color = .{ 0.2, 0.4, 0.6, 1 } };
    const box: gpu.Instance = .{ .rect = .{ 10, 10, 50, 30 }, .color = .{ 1, 0, 0, 1 }, .radius = 6 };
    const pane: gpu.Instance = .{ .rect = .{ 20, 5, 40, 40 }, .color = .{ 1, 1, 1, 0.1 }, .uv = .{ 4, 4, 1, 1 }, .border_color = .{ 0, 1, 1, 1 }, .border_width = 2, .kind = gpu.Kind.glass };
    for ([_][]const gpu.Instance{ &.{ base, box }, &.{ base, box, pane } }) |instances| {
        var shots: [2][80 * 60 * 4]u8 = undefined;
        for (&shots, [_]bool{ false, true }) |*shot, direct| {
            r.direct = direct;
            r.frame.deinit();
            r.draw(instances, .{ .w = 80, .h = 60 }, 1, .black, target.fbo, 0);
            // The renderer's own frame is made only for the glass.
            try testing.expectEqual(!direct or instances.len == 3, r.frame.fbo != 0);
            g.glBindFramebuffer(gl.READ_FRAMEBUFFER, target.fbo);
            g.glReadPixels(0, 0, 80, 60, gl.RGBA, gl.UNSIGNED_BYTE, shot);
        }
        try testing.expectEqualSlices(u8, &shots[0], &shots[1]);
        // The middle of the box, then of the background.
        if (instances.len == 2) try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, shots[1][(35 * 80 + 30) * 4 ..][0..4]);
        try testing.expectEqualSlices(u8, &.{ 51, 102, 153, 255 }, shots[1][0..4]);
    }
}

/// Upright sides and clips that run through pixels' middles: the same pixels
/// as the CPU renderer's, one instance at a time. A box's or triangle's level
/// side through them is left out: OpenGL, drawing upside down, holds the
/// bottom one, where Metal, Direct3D and the CPU renderer hold the top one.
fn halfPixels(es: bool) !void {
    const red = [4]f32{ 1, 0, 0, 1 };
    var r = if (es) try Renderer.initEs() else try Renderer.init();
    defer r.deinit();
    var wrong: usize = 0;
    for ([_]bool{ false, true }) |batched| {
        if (batched) try r.batch();
        for ([_]f32{ 1, 2 }) |scale| {
            const h = 0.5 / scale;
            const cases = [_]gpu.Instance{
                .{ .rect = .{ 1 + h, 1, 3, 3 }, .color = red },
                .{ .rect = .{ 0, 0, 8, 8 }, .color = red, .clip = .{ 1 + h, 2 + h, 4 + h, 5 + h } },
                .{ .rect = .{ 1 + h, 0, 8, 4 }, .color = red, .uv = .{ 1 + h, 0, 8, 0 }, .border_color = .{ 1 + h, 4, 0, 0 }, .kind = gpu.Kind.triangle },
                .{ .rect = .{ 0, 0, 4 + h, 4 }, .color = red, .uv = .{ 4 + h, 0, 4 + h, 4 }, .border_color = .{ 0, 0, 0, 0 }, .kind = gpu.Kind.triangle },
            };
            for (cases, 0..) |one, n| {
                r.draw(&.{one}, .{ .w = 12, .h = 12 }, scale, .black, 0, 0);
                const ours = try r.read(testing.allocator);
                defer ours.deinit(testing.allocator);
                const cpu = try testing.allocator.alignedAlloc(u8, .@"4", ours.bytes.len);
                defer testing.allocator.free(cpu);
                raster.draw(.{ .bytes = cpu, .width = ours.width, .height = ours.height }, &.{one}, .{ .pixels = &.{}, .size = 0 }, .{}, scale, .black);
                // A pixel half covered may round either way.
                for (cpu, ours.bytes) |a, b| {
                    if (@max(a, b) - @min(a, b) > 1) break;
                } else continue;
                wrong += 1;
                std.debug.print("OpenGL{s} vs CPU, case {d} at {d}, batched {}\n", .{ if (es) " ES" else "", n, scale, batched });
                for (0..ours.height) |y| {
                    for (0..ours.width) |x| {
                        const at = (y * ours.width + x) * 4 + 2;
                        std.debug.print("{c}", .{@as(u8, if (cpu[at] != 0 and ours.bytes[at] != 0) '#' else if (cpu[at] != 0) 'c' else if (ours.bytes[at] != 0) 'g' else '.')});
                    }
                    std.debug.print("\n", .{});
                }
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

/// The scenes, drawn by both renderers.
fn scenes(es: bool) !void {
    const gpa = testing.allocator;
    // A gradient picture, half transparent at one end.
    var px: [48 * 32 * 4]u8 = undefined;
    for (0..32) |y| for (0..48) |x| {
        const a: u8 = @intCast(255 - x * 2);
        px[(y * 48 + x) * 4 ..][0..4].* = .{ @intCast(y * 8 * a / 255), @intCast(x * 5 * a / 255), @intCast(200 * @as(u32, a) / 255), a };
    };
    const picture = try @import("png.zig").encode(gpa, .{ .bytes = &px, .width = 48, .height = 32 });
    defer gpa.free(picture);
    {
        const Scene = @import("tests_raster.zig").Scene;
        var s: Scene = .{ .picture = picture };
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, Scene.view), .{ .width = 360, .height = 300 });
        defer t.deinit();
        t.settle(1);
        // The Metal comparison's limits. Measured on an Intel Arc (Mesa):
        // a mean of 0.004 and at worst 1 level apart.
        try compare(&t, .{ .mean = 0.05, .worst = 16, .off_in = 1000 }, es);
    }
    for ([_]ui.Theme{ .light, .dark_theme }) |theme| {
        const Scene = @import("tests_glass.zig").Scene;
        var s: Scene = .{};
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, Scene.view), .{ .width = 360, .height = 290, .theme = theme });
        defer t.deinit();
        t.settle(1);
        // Measured: a mean of 0.015 and at worst 2 levels apart.
        try compare(&t, .{ .mean = 0.1, .worst = 24, .off_in = 500 }, es);
    }
    {
        // Lines, dashes, a filled polygon (triangles meeting at an edge).
        const Scene = @import("tests_canvas.zig").Scene;
        var s: Scene = .{};
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, Scene.view), .{ .width = 240, .height = 180 });
        defer t.deinit();
        t.settle(0.1);
        try compare(&t, .{ .mean = 0.05, .worst = 32, .off_in = 1000 }, es);
    }
    {
        const Scene = @import("tests_scroll_fade.zig").Scene;
        var s: Scene = .{ .opacity = 0.65 };
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, Scene.view), .{ .width = 140, .height = 110, .scale = 1 });
        defer t.deinit();
        t.settle(0.1);
        try compare(&t, .{ .mean = 0.05, .worst = 16, .off_in = 1000 }, es);
    }
    {
        var s: @import("tests_spin_pulse.zig").SpinPulse = .{};
        var t: ui.Tester = undefined;
        try t.init(gpa, .init(&s, @import("tests_spin_pulse.zig").SpinPulse.view), .{ .width = 120, .height = 60, .scale = 1 });
        defer t.deinit();
        // Turned by a 3-4-5 triangle's angle, where every pixel's middle is a
        // tenth of a pixel or more from the bar's edges. A driver may place
        // corners to only a sixteenth (OpenGL ES's least, as the Android
        // emulator's does): one nearer falls to either side.
        t.time = @floatCast(std.math.atan2(@as(f64, 3), 4) / std.math.pi);
        t.frame();
        try compare(&t, .{ .mean = 0.1, .worst = 24, .off_in = 500 }, es);
    }
}
