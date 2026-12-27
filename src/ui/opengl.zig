//! The OpenGL renderer (3.3 core, or OpenGL ES 3 on Android and, as WebGL2,
//! in the browser), as metal.zig draws: instanced quads, or what
//! gl_quads.zig makes of them (`batch`), split by panes of glass, each of which reads what was
//! drawn before it. The frame is drawn into a texture of the renderer's own
//! (so that glass can read it), then copied to the target framebuffer; or
//! right into that, where `direct` allows it. A context must be current; `gl.load` (or `gl.loadEs`, `gl.loadWeb`) must have succeeded.
//! OpenGL ES has no BGRA textures: pictures go up as they are and the
//! shaders read them swapped.
const std = @import("std");
const types = @import("types.zig");
const gpu = @import("gpu.zig");
const glass = @import("glass.zig");
const raster = @import("raster.zig");
const gl = @import("gl.zig");

const gl_quads = @import("gl_quads.zig");

const source = @embedFile("shader_shapes.glsl") ++ @embedFile("shader.glsl") ++ @embedFile("shader_quick.glsl");
const stride = @sizeOf(gpu.Instance);
const allocator = std.heap.page_allocator;

/// A texture and the framebuffer that draws into it.
const Target = struct {
    texture: u32 = 0,
    fbo: u32 = 0,
    w: usize = 0,
    h: usize = 0,

    /// At least `w` × `h` (exactly, when `exact`), made or remade.
    pub fn reserve(t: *Target, w: usize, h: usize, exact: bool, format: u32) void {
        const fits = if (exact) w == t.w and h == t.h else w <= t.w and h <= t.h;
        if (t.fbo != 0 and fits) return;
        t.deinit();
        t.w = if (exact) w else @max(w, t.w);
        t.h = if (exact) h else @max(h, t.h);
        const g = &gl.api;
        t.texture = newTexture(gl.RGBA8, @intCast(t.w), @intCast(t.h), format, null, gl.NEAREST);
        g.glGenFramebuffers(1, &t.fbo);
        g.glBindFramebuffer(gl.FRAMEBUFFER, t.fbo);
        g.glFramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t.texture, 0);
    }

    pub fn deinit(t: *Target) void {
        if (t.fbo != 0) gl.api.glDeleteFramebuffers(1, &t.fbo);
        if (t.texture != 0) gl.api.glDeleteTextures(1, &t.texture);
        t.fbo = 0;
        t.texture = 0;
    }
};

pub const Renderer = struct {
    /// OpenGL ES 3, not OpenGL 3.3.
    es: bool = false,
    /// Draw a frame without glass right into the target, which then needs
    /// the frame's size and nothing kept from the last one. `read` has no
    /// such frame.
    direct: bool = false,
    /// The target's size, where it isn't the frame's: the frame, drawn
    /// larger to be smoother, is averaged down to it.
    output: ?[2]usize = null,
    /// Averages a frame down to `output`; made for the first.
    resolve: u32 = 0,
    /// Draw with `quads`: see `batch`.
    batched: bool = false,
    quad: u32,
    /// The programs of `quads`; 0 for `full`, which is `quad`'s.
    quick: std.EnumArray(gl_quads.Program, u32) = .initFill(0),
    pane: u32,
    down: u32,
    blur: u32,
    glass_failed: bool = false,
    vao: u32 = 0,
    /// For passes, which read no instances.
    empty_vao: u32 = 0,
    vbo: u32 = 0,
    /// The quads of `quick`: their corners, and the order they are drawn in,
    /// which is made once for `indexed` quads and again only for more.
    quads_vao: u32 = 0,
    quads_vbo: u32 = 0,
    indices: u32 = 0,
    indexed: usize = 0,
    quads: gl_quads.Quads = .{},
    /// Whether the program has this frame's uniforms and atlas.
    set: std.EnumSet(gl_quads.Program) = .empty,
    atlas: u32 = 0,
    atlas_size: u32 = 0,
    atlas_generation: u64 = std.math.maxInt(u64),
    /// `Mask.resets` and `Mask.settled` as they were then.
    atlas_resets: u64 = 0,
    atlas_settled: u32 = 0,
    images: u32 = 0,
    images_generation: u64 = std.math.maxInt(u64),
    frame: Target = .{},
    /// What is drawn into now: the frame, a group's layer, or the target.
    into: Target = .{},
    groups: std.ArrayList(Target) = .empty,
    group_texture: u32 = 0,
    /// A pane's backdrop ends in `a`; `b` holds the blur between passes.
    a: Target = .{},
    b: Target = .{},

    /// For OpenGL 3.3.
    pub fn init() !Renderer {
        return start(false);
    }

    /// For OpenGL ES 3.
    pub fn initEs() !Renderer {
        return start(true);
    }

    fn start(es: bool) !Renderer {
        const g = &gl.api;
        var r: Renderer = .{ .es = es, .quad = 0, .pane = 0, .down = 0, .blur = 0 };
        errdefer r.deinit();
        // Compile only the quads' programs up front; Liquid Glass programs
        // are compiled lazily on the first glass pane (`ensureGlass`).
        r.quad = try program(es, "QUAD_VS", "QUAD_FS");
        g.glGenVertexArrays(1, &r.vao);
        g.glGenVertexArrays(1, &r.empty_vao);
        g.glGenBuffers(1, &r.vbo);
        g.glBindVertexArray(r.vao);
        g.glBindBuffer(gl.ARRAY_BUFFER, r.vbo);
        for (0..12) |k| {
            g.glEnableVertexAttribArray(@intCast(k));
            g.glVertexAttribDivisor(@intCast(k), 1);
        }
        // Until a picture comes, one transparent texel stands in.
        r.images = newTexture(gl.RGBA8, 1, 1, r.bgra(), &[4]u8{ 0, 0, 0, 0 }, gl.LINEAR);
        return r;
    }

    /// Whether the driver called `name` draws on the CPU, or may: some browsers
    /// tell no name, or one that stands for any. Batching for a GPU costs a
    /// few milliseconds of a frame; not batching for a CPU, most of a second.
    pub fn drawsOnCpu(name: []const u8) bool {
        if (name.len == 0) return true;
        const software = [_][]const u8{ "SwiftShader", "llvmpipe", "softpipe", "Basic Render", "Software Rasterizer", "Apple Software" };
        const masked = [_][]const u8{ "Mozilla", "Generic Renderer", "WebKit WebGL" };
        for (software ++ masked) |one| {
            if (std.mem.find(u8, name, one) != null) return true;
        }
        return false;
    }

    /// Draws from now on in as few and as plain draws as gl_quads.zig finds.
    /// For a driver that draws on the CPU, where it saves most of a frame's
    /// time; a GPU gains less than finding them takes.
    pub fn batch(r: *Renderer) !void {
        const g = &gl.api;
        r.quick.set(.flat, try program(r.es, "FLAT_VS", "FLAT_FS"));
        inline for (.{ .box, .rounded, .shadow, .glyph, .shape }, .{ "BOX_FS", "ROUNDED_FS", "SHADOW_FS", "GLYPH_FS", "SHAPE_FS" }) |kind, fs|
            r.quick.set(kind, try program(r.es, "QUICK_VS", fs));
        g.glGenVertexArrays(1, &r.quads_vao);
        g.glGenBuffers(1, &r.quads_vbo);
        g.glGenBuffers(1, &r.indices);
        g.glBindVertexArray(r.quads_vao);
        g.glBindBuffer(gl.ARRAY_BUFFER, r.quads_vbo);
        g.glBindBuffer(gl.ELEMENT_ARRAY_BUFFER, r.indices);
        inline for (@typeInfo(gl_quads.Vertex).@"struct".field_names, 0..) |name, k| {
            const of = @typeInfo(@FieldType(gl_quads.Vertex, name)).array;
            const kind: u32 = switch (of.child) {
                f32 => gl.FLOAT,
                u8 => gl.UNSIGNED_BYTE,
                else => comptime unreachable,
            };
            g.glEnableVertexAttribArray(k);
            g.glVertexAttribPointer(k, of.len, kind, @intFromBool(kind != gl.FLOAT), @sizeOf(gl_quads.Vertex), @offsetOf(gl_quads.Vertex, name));
        }
        r.batched = true;
    }

    /// The longest side a texture may have here.
    pub fn maxTextureSide() u32 {
        var v: i32 = 0;
        gl.api.glGetIntegerv(0x0D33, &v); // GL_MAX_TEXTURE_SIZE
        return if (v > 0) @intCast(v) else 2048;
    }

    /// The format BGRA pixels go up as: OpenGL ES takes them for RGBA.
    fn bgra(r: *const Renderer) u32 {
        return if (r.es) gl.RGBA else gl.BGRA;
    }

    pub fn deinit(r: *Renderer) void {
        const g = &gl.api;
        for ([_]u32{ r.quad, r.pane, r.down, r.blur, r.resolve } ++ r.quick.values) |p| if (p != 0) g.glDeleteProgram(p);
        if (r.vao != 0) g.glDeleteVertexArrays(1, &r.vao);
        if (r.empty_vao != 0) g.glDeleteVertexArrays(1, &r.empty_vao);
        if (r.quads_vao != 0) g.glDeleteVertexArrays(1, &r.quads_vao);
        for ([_]u32{ r.vbo, r.quads_vbo, r.indices }) |b| if (b != 0) g.glDeleteBuffers(1, &b);
        r.quads.deinit(allocator);
        for ([_]u32{ r.atlas, r.images }) |t| if (t != 0) g.glDeleteTextures(1, &t);
        r.frame.deinit();
        for (r.groups.items) |*group| group.deinit();
        r.groups.deinit(allocator);
        r.a.deinit();
        r.b.deinit();
    }

    /// Brings the GPU's copies of the glyph and picture atlases up to date.
    pub fn sync(r: *Renderer, mask: raster.Mask, mask_generation: u64, pictures: raster.Pictures, pictures_generation: u64) void {
        const g = &gl.api;
        g.glPixelStorei(gl.UNPACK_ALIGNMENT, 1);
        if (mask.size > 0 and (mask_generation != r.atlas_generation or mask.size != r.atlas_size)) {
            const s: i32 = @intCast(mask.size);
            if (mask.size != r.atlas_size) {
                if (r.atlas != 0) g.glDeleteTextures(1, &r.atlas);
                r.atlas = newTexture(gl.R8, s, s, gl.RED, mask.pixels.ptr, gl.LINEAR);
                r.atlas_size = mask.size;
            } else {
                const same = mask.resets == r.atlas_resets;
                const from = if (same) r.atlas_settled else 0;
                const to = if (same) @min(mask.used, mask.size) else mask.size;
                g.glBindTexture(gl.TEXTURE_2D, r.atlas);
                if (from < to) g.glTexSubImage2D(gl.TEXTURE_2D, 0, 0, @intCast(from), s, @intCast(to - from), gl.RED, gl.UNSIGNED_BYTE, mask.pixels[@as(usize, from) * mask.size ..].ptr);
            }
            r.atlas_generation = mask_generation;
            r.atlas_resets = mask.resets;
            r.atlas_settled = mask.settled;
        }
        if (pictures.size > 0 and pictures_generation != r.images_generation) {
            const s: i32 = @intCast(pictures.size);
            g.glDeleteTextures(1, &r.images);
            r.images = newTexture(gl.RGBA8, s, s, r.bgra(), pictures.pixels.ptr, gl.LINEAR);
            r.images_generation = pictures_generation;
        }
    }

    /// Draws `instances` over `clear`, `size` points at `scale`, into the
    /// renderer's frame, then copies it to framebuffer `target`.
    pub fn draw(r: *Renderer, instances: []const gpu.Instance, size: types.Size, scale: f32, clear: types.Color, target: u32, time: f64) void {
        const g = &gl.api;
        const w: usize = @intFromFloat(@max(1, @round(size.w * scale)));
        const h: usize = @intFromFloat(@max(1, @round(size.h * scale)));
        if (r.batched) r.quads.build(allocator, instances, w, h, scale, clear) catch return;
        const direct = r.direct and r.output == null and for (instances) |*i| {
            if (i.kind == gpu.Kind.glass) break false;
        } else true;
        if (direct) {
            r.into = .{ .fbo = target, .w = w, .h = h };
        } else {
            r.frame.reserve(w, h, true, r.bgra());
            r.into = r.frame;
        }
        for ([_]u32{ gl.DITHER, gl.SCISSOR_TEST, gl.DEPTH_TEST }) |cap| g.glDisable(cap);
        // OpenGL ES has no switch for it: its framebuffers aren't sRGB.
        if (!r.es) g.glDisable(gl.FRAMEBUFFER_SRGB);
        g.glBindFramebuffer(gl.FRAMEBUFFER, r.into.fbo);
        g.glViewport(0, 0, @intCast(w), @intCast(h));
        // Opaque, but a clear of nothing at all is kept (a transparent
        // window's, whose GL area has an alpha channel).
        const color = if (r.batched) r.quads.clear else clear;
        g.glClearColor(color.r, color.g, color.b, if (color.a == 0) 0 else 1);
        g.glClear(gl.COLOR_BUFFER_BIT);
        r.upload(instances);
        r.set = .empty;
        r.group_texture = 0;
        r.drawSpan(instances, size, scale, 0, instances.len, 0, time, false);
        if (direct) return;
        if (r.output) |to| if (r.average(target, to)) return;
        const out = r.output orelse .{ w, h };
        g.glBindFramebuffer(gl.READ_FRAMEBUFFER, r.frame.fbo);
        g.glBindFramebuffer(gl.DRAW_FRAMEBUFFER, target);
        g.glBlitFramebuffer(0, 0, @intCast(w), @intCast(h), 0, 0, @intCast(out[0]), @intCast(out[1]), gl.COLOR_BUFFER_BIT, if (r.output == null) gl.NEAREST else gl.LINEAR);
    }

    /// Draws the frame into framebuffer `target`, `to` in size, each pixel
    /// from the middle of the frame's texels it covers: at half the size,
    /// their average. A driver that draws on the CPU does this in two thirds
    /// of a blit's time. False without the program.
    fn average(r: *Renderer, target: u32, to: [2]usize) bool {
        const g = &gl.api;
        if (r.resolve == 0) r.resolve = program(r.es, "PASS_VS", "RESOLVE_FS") catch return false;
        g.glBindFramebuffer(gl.FRAMEBUFFER, target);
        g.glViewport(0, 0, @intCast(to[0]), @intCast(to[1]));
        g.glDisable(gl.BLEND);
        g.glBindVertexArray(r.empty_vao);
        g.glUseProgram(r.resolve);
        g.glUniform2f(g.glGetUniformLocation(r.resolve, "size"), @floatFromInt(to[0]), @floatFromInt(to[1]));
        bindTexture(r.resolve, "src", 0, r.frame.texture);
        for ([_]u32{ gl.TEXTURE_MIN_FILTER, gl.TEXTURE_MAG_FILTER }) |filter| g.glTexParameteri(gl.TEXTURE_2D, filter, gl.LINEAR);
        g.glDrawArrays(gl.TRIANGLES, 0, 3);
        return true;
    }

    /// The frame's instances, and its quads where they are `batched`.
    fn upload(r: *Renderer, instances: []const gpu.Instance) void {
        const g = &gl.api;
        const whole = if (r.batched) r.quads.instances.items else instances;
        if (whole.len > 0) {
            g.glBindBuffer(gl.ARRAY_BUFFER, r.vbo);
            g.glBufferData(gl.ARRAY_BUFFER, @intCast(whole.len * stride), whole.ptr, gl.STREAM_DRAW);
        }
        if (!r.batched) return;
        const vertices = r.quads.vertices.items;
        if (vertices.len == 0) return;
        g.glBindVertexArray(r.quads_vao);
        g.glBindBuffer(gl.ARRAY_BUFFER, r.quads_vbo);
        g.glBufferData(gl.ARRAY_BUFFER, @intCast(vertices.len * @sizeOf([4]gl_quads.Vertex)), vertices.ptr, gl.STREAM_DRAW);
        r.index(vertices.len) catch {};
    }

    /// Makes the order of `count` quads and some more, unless it is there.
    /// Their vertex array is bound.
    fn index(r: *Renderer, count: usize) !void {
        if (count <= r.indexed) return;
        const room = try std.math.ceilPowerOfTwo(usize, @max(count, 4096));
        const all = try allocator.alloc([6]u32, room);
        defer allocator.free(all);
        for (all, 0..) |*six, n| six.* = gl_quads.indices(@intCast(n));
        gl.api.glBufferData(gl.ELEMENT_ARRAY_BUFFER, @intCast(room * @sizeOf([6]u32)), all.ptr, gl.STATIC_DRAW);
        r.indexed = room;
    }

    fn drawSpan(r: *Renderer, instances: []const gpu.Instance, size: types.Size, scale: f32, begin: usize, last: usize, depth: usize, time: f64, skip_glass: bool) void {
        const g = &gl.api;
        var first = begin;
        while (first < last) {
            var end = first;
            while (end < last and instances[end].kind != gpu.Kind.glass and instances[end].kind != gpu.Kind.layer_begin) end += 1;
            r.drawRange(size, scale, first, end - first, time);
            if (end == last) break;
            if (instances[end].kind == gpu.Kind.glass) {
                if (!skip_glass) r.drawPane(instances, end, size, scale, time);
                first = end + 1;
                continue;
            }
            const close = gpu.groupEnd(instances[0..last], end) orelse break;
            const masked = instances[close].border_color[2] > 0 or instances[close].border_color[3] > 0;
            if (!masked) {
                var at = end + 1;
                while (at < close) : (at += 1) {
                    if (instances[at].kind == gpu.Kind.layer_begin) {
                        at = gpu.groupEnd(instances[0..close], at) orelse break;
                        continue;
                    }
                    if (instances[at].kind == gpu.Kind.glass) r.drawPane(instances, at, size, scale, time);
                }
            }
            while (r.groups.items.len <= depth) r.groups.append(allocator, .{}) catch return;
            var group = r.groups.items[depth];
            group.reserve(r.into.w, r.into.h, true, r.bgra());
            const parent = r.into;
            r.into = group;
            r.group_texture = 0;
            g.glActiveTexture(gl.TEXTURE0 + 2);
            g.glBindTexture(gl.TEXTURE_2D, 0);
            g.glBindFramebuffer(gl.FRAMEBUFFER, group.fbo);
            g.glClearColor(0, 0, 0, 0);
            g.glClear(gl.COLOR_BUFFER_BIT);
            r.drawSpan(instances, size, scale, end + 1, close, depth + 1, time, !masked);
            r.groups.items[depth] = r.into;
            r.into = parent;
            g.glBindFramebuffer(gl.FRAMEBUFFER, parent.fbo);
            r.group_texture = group.texture;
            r.drawRange(size, scale, close, 1, time);
            r.group_texture = 0;
            first = close + 1;
        }
    }

    /// The last frame's pixels: BGRA, premultiplied, top row first.
    pub fn read(r: *Renderer, gpa: std.mem.Allocator) !gpu.Pixels {
        const g = &gl.api;
        const w = r.frame.w;
        const h = r.frame.h;
        const bytes = try gpa.alloc(u8, w * h * 4);
        errdefer gpa.free(bytes);
        const row = try gpa.alloc(u8, w * 4);
        defer gpa.free(row);
        g.glBindFramebuffer(gl.READ_FRAMEBUFFER, r.frame.fbo);
        g.glPixelStorei(gl.PACK_ALIGNMENT, 1);
        // OpenGL ES reads RGBA only: swapped back after.
        g.glReadPixels(0, 0, @intCast(w), @intCast(h), if (r.es) gl.RGBA else gl.BGRA, gl.UNSIGNED_BYTE, bytes.ptr);
        if (r.es) {
            var i: usize = 0;
            while (i < bytes.len) : (i += 4) std.mem.swap(u8, &bytes[i], &bytes[i + 2]);
        }
        // GL's rows go up from the bottom.
        for (0..h / 2) |y| {
            const top = bytes[y * w * 4 ..][0 .. w * 4];
            const bottom = bytes[(h - 1 - y) * w * 4 ..][0 .. w * 4];
            @memcpy(row, top);
            @memcpy(top, bottom);
            @memcpy(bottom, row);
        }
        return .{ .bytes = bytes, .width = w, .height = h };
    }

    /// Draws instances [first, first + count).
    fn drawRange(r: *Renderer, size: types.Size, scale: f32, first: usize, count: usize, time: f64) void {
        if (count == 0) return;
        const all: gl_quads.Batch = .{ .program = .full, .first = first, .count = count, .source = first };
        for (if (r.batched) r.quads.range(first, count) else &.{all}) |b| switch (b.program) {
            .full => r.drawInstances(r.quad, size, scale, b, time),
            else => r.drawQuads(size, scale, b),
        };
    }

    fn drawQuads(r: *Renderer, size: types.Size, scale: f32, b: gl_quads.Batch) void {
        const g = &gl.api;
        // No memory for their order.
        if (b.first + b.count > r.indexed) return;
        const prog = r.quick.get(b.program);
        g.glUseProgram(prog);
        if (!r.set.contains(b.program)) {
            r.set.insert(b.program);
            g.glUniform2f(g.glGetUniformLocation(prog, "viewport"), size.w, size.h);
            g.glUniform1f(g.glGetUniformLocation(prog, "scale"), scale);
            bindTexture(prog, "atlas", 0, r.atlas);
            g.glEnable(gl.BLEND);
            g.glBlendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
        }
        if (b.program == .rounded) {
            g.glUniform4f(g.glGetUniformLocation(prog, "clip"), b.clip[0], b.clip[1], b.clip[2], b.clip[3]);
            g.glUniform1f(g.glGetUniformLocation(prog, "clip_round"), b.clip[4]);
        }
        g.glBindVertexArray(r.quads_vao);
        g.glDrawElements(gl.TRIANGLES, @intCast(b.count * 6), gl.UNSIGNED_INT, b.first * @sizeOf([6]u32));
    }

    /// Draws the instances of `b` with `prog`.
    fn drawInstances(r: *Renderer, prog: u32, size: types.Size, scale: f32, b: gl_quads.Batch, time: f64) void {
        const g = &gl.api;
        g.glUseProgram(prog);
        g.glUniform2f(g.glGetUniformLocation(prog, "viewport"), size.w, size.h);
        g.glUniform1f(g.glGetUniformLocation(prog, "scale"), scale);
        g.glUniform1f(g.glGetUniformLocation(prog, "time"), @floatCast(time));
        g.glBindVertexArray(r.vao);
        g.glBindBuffer(gl.ARRAY_BUFFER, r.vbo);
        // The instances from `b.first` on: rect, colors, uv, clip, then the
        // four floats after them.
        for (0..12) |k| g.glVertexAttribPointer(@intCast(k), 4, gl.FLOAT, 0, stride, b.first * stride + k * 16);
        g.glEnable(gl.BLEND);
        // Premultiplied alpha: one, one minus source alpha.
        g.glBlendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
        bindTexture(prog, "atlas", 0, r.atlas);
        bindTexture(prog, "images", 1, r.images);
        bindTexture(prog, "group_layer", 2, r.group_texture);
        g.glDrawArraysInstanced(gl.TRIANGLE_STRIP, 0, 4, @intCast(b.count));
    }

    fn ensureGlass(r: *Renderer) bool {
        if (r.pane != 0) return true;
        if (r.glass_failed) return false;
        const g = &gl.api;
        r.pane = program(r.es, "QUAD_VS", "GLASS_FS") catch {
            r.glass_failed = true;
            return false;
        };
        r.down = program(r.es, "PASS_VS", "DOWN_FS") catch {
            g.glDeleteProgram(r.pane);
            r.pane = 0;
            r.glass_failed = true;
            return false;
        };
        r.blur = program(r.es, "PASS_VS", "BLUR_FS") catch {
            g.glDeleteProgram(r.down);
            g.glDeleteProgram(r.pane);
            r.down = 0;
            r.pane = 0;
            r.glass_failed = true;
            return false;
        };
        return true;
    }

    /// Pane `at`: its backdrop from what was drawn, then the pane.
    fn drawPane(r: *Renderer, instances: []const gpu.Instance, at: usize, size: types.Size, scale: f32, time: f64) void {
        if (!r.ensureGlass()) return;
        const g = &gl.api;
        const b = glass.backdropFor(instances[at], scale, r.into.w, r.into.h) orelse return;
        const w: usize = @intCast(b.w);
        const h: usize = @intCast(b.h);
        r.a.reserve(w, h, false, r.bgra());
        r.b.reserve(w, h, false, r.bgra());
        g.glDisable(gl.BLEND);
        g.glBindVertexArray(r.empty_vao);
        g.glUseProgram(r.down);
        g.glUniform4i(g.glGetUniformLocation(r.down, "area"), b.area[0], b.area[1], b.area[2], b.area[3]);
        g.glUniform1i(g.glGetUniformLocation(r.down, "down"), b.down);
        g.glUniform1i(g.glGetUniformLocation(r.down, "frame_height"), @intCast(r.into.h));
        pass(r.down, r.into.texture, &r.a, b, w, h);
        if (b.sigma > 0) {
            g.glUseProgram(r.blur);
            g.glUniform1i(g.glGetUniformLocation(r.blur, "radius"), b.radius);
            g.glUniform1f(g.glGetUniformLocation(r.blur, "sigma"), b.sigma);
            g.glUniform4f(g.glGetUniformLocation(r.blur, "progressive"), b.progressive[0], b.progressive[1], b.progressive[2], 0);
            g.glUniform2i(g.glGetUniformLocation(r.blur, "dir"), 1, 0);
            pass(r.blur, r.a.texture, &r.b, b, w, h);
            g.glUniform2i(g.glGetUniformLocation(r.blur, "dir"), 0, 1);
            pass(r.blur, r.b.texture, &r.a, b, w, h);
        }
        g.glBindFramebuffer(gl.FRAMEBUFFER, r.into.fbo);
        g.glViewport(0, 0, @intCast(r.into.w), @intCast(r.into.h));
        g.glUseProgram(r.pane);
        g.glUniform2f(g.glGetUniformLocation(r.pane, "origin"), @floatFromInt(b.area[0]), @floatFromInt(b.area[1]));
        g.glUniform2f(g.glGetUniformLocation(r.pane, "size"), @floatFromInt(b.w), @floatFromInt(b.h));
        g.glUniform1f(g.glGetUniformLocation(r.pane, "down"), @floatFromInt(b.down));
        bindTexture(r.pane, "backdrop", 2, r.a.texture);
        const own: gl_quads.Batch = if (r.batched) r.quads.range(at, 1)[0] else .{ .program = .full, .first = at, .count = 1, .source = at };
        r.drawInstances(r.pane, size, scale, own, time);
        // The passes took the atlas's place.
        r.set = .empty;
    }

    /// One pass of a pane's backdrop: `prog` reading `src` into `dst`'s
    /// first `w` × `h` texels.
    fn pass(prog: u32, src: u32, dst: *Target, b: glass.Backdrop, w: usize, h: usize) void {
        const g = &gl.api;
        g.glBindFramebuffer(gl.FRAMEBUFFER, dst.fbo);
        g.glViewport(0, 0, @intCast(w), @intCast(h));
        g.glUniform2i(g.glGetUniformLocation(prog, "size"), b.w, b.h);
        // The frame (averaging) or the last pass (blurring).
        bindTexture(prog, "frame", 0, src);
        bindTexture(prog, "src", 0, src);
        g.glDrawArrays(gl.TRIANGLES, 0, 3);
    }
};

fn bindTexture(prog: u32, name: [*:0]const u8, unit: u32, texture: u32) void {
    const g = &gl.api;
    const at = g.glGetUniformLocation(prog, name);
    if (at < 0) return;
    g.glActiveTexture(gl.TEXTURE0 + unit);
    g.glBindTexture(gl.TEXTURE_2D, texture);
    g.glUniform1i(at, @intCast(unit));
}

fn newTexture(internal: i32, w: i32, h: i32, format: u32, data: ?*const anyopaque, filter: i32) u32 {
    const g = &gl.api;
    var t: u32 = 0;
    g.glGenTextures(1, &t);
    g.glBindTexture(gl.TEXTURE_2D, t);
    g.glTexImage2D(gl.TEXTURE_2D, 0, internal, w, h, 0, format, gl.UNSIGNED_BYTE, data);
    g.glTexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, filter);
    g.glTexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, filter);
    g.glTexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    g.glTexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    return t;
}

/// A program of `source`'s two stages, by their defines.
fn program(es: bool, comptime vs: []const u8, comptime fs: []const u8) !u32 {
    const g = &gl.api;
    const v = try shader(es, gl.VERTEX_SHADER, vs);
    defer g.glDeleteShader(v);
    const f = try shader(es, gl.FRAGMENT_SHADER, fs);
    defer g.glDeleteShader(f);
    const p = g.glCreateProgram();
    g.glAttachShader(p, v);
    g.glAttachShader(p, f);
    g.glLinkProgram(p);
    var ok: i32 = 0;
    g.glGetProgramiv(p, gl.LINK_STATUS, &ok);
    if (ok == 0) {
        var log: [2048]u8 = undefined;
        var len: i32 = 0;
        g.glGetProgramInfoLog(p, log.len, &len, &log);
        std.log.err("nanoui: OpenGL {s}+{s}: {s}", .{ vs, fs, log[0..@intCast(len)] });
        g.glDeleteProgram(p);
        return error.ShaderLink;
    }
    return p;
}

fn shader(es: bool, kind: u32, comptime define: []const u8) !u32 {
    const g = &gl.api;
    const s = g.glCreateShader(kind);
    const text = if (es)
        "#version 300 es\nprecision highp float;\nprecision highp int;\nprecision highp sampler2D;\n#define " ++ define ++ "\n" ++ source
    else
        "#version 330 core\n#define " ++ define ++ "\n" ++ source;
    const ptrs = [1][*]const u8{text.ptr};
    const lens = [1]i32{@intCast(text.len)};
    g.glShaderSource(s, 1, &ptrs, &lens);
    g.glCompileShader(s);
    var ok: i32 = 0;
    g.glGetShaderiv(s, gl.COMPILE_STATUS, &ok);
    if (ok == 0) {
        var log: [2048]u8 = undefined;
        var len: i32 = 0;
        g.glGetShaderInfoLog(s, log.len, &len, &log);
        std.log.err("nanoui: OpenGL {s}: {s}", .{ define, log[0..@intCast(len)] });
        g.glDeleteShader(s);
        return error.ShaderCompile;
    }
    return s;
}
