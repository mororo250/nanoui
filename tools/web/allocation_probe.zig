//! A view of most kinds of content, and how often memory was asked for or
//! given back: a frame like the last should do neither.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

/// The page's allocator for what isn't given one (`std.heap.page_allocator`).
pub const os = struct {
    pub const heap = struct {
        pub const page_allocator = counted;
    };
};

const counted: std.mem.Allocator = .{ .ptr = undefined, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
const memory = std.heap.wasm_allocator;
var calls: u32 = 0;

fn alloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
    calls += 1;
    return memory.rawAlloc(len, alignment, address);
}

fn resize(_: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, len: usize, address: usize) bool {
    calls += 1;
    return memory.rawResize(bytes, alignment, len, address);
}

fn remap(_: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, len: usize, address: usize) ?[*]u8 {
    calls += 1;
    return memory.rawRemap(bytes, alignment, len, address);
}

fn free(_: *anyopaque, bytes: []u8, alignment: std.mem.Alignment, address: usize) void {
    calls += 1;
    memory.rawFree(bytes, alignment, address);
}

export fn allocation_calls() u32 {
    return calls;
}

const State = struct {
    name: ui.TextBuffer = .{},
    frame: u32 = 0,

    fn view(s: *State, c: *ui.Context) void {
        s.frame += 1;
        const root = ui.div(c).column().sizeFull().p(20).gap(8);
        defer root.end();
        _ = ui.textField(c, &s.name, .{ .placeholder = "Name" });
        for (0..200) |i| _ = ui.button(c, c.print("Button {d}", .{i}), .{});
        const cv = ui.canvas(c, .{ .width = .fill, .height = .{ .px = 100 } });
        // Another place every frame, as while a drawing is moved.
        const x: f32 = @floatFromInt(s.frame % 7);
        for (0..50) |i| {
            const y: f32 = @floatFromInt(i * 2);
            const corners = [_]ui.Point{ .{ .x = x, .y = y }, .{ .x = x + 40, .y = y }, .{ .x = x + 20, .y = y + 30 }, .{ .x = x + 10, .y = y + 40 } };
            cv.fill(&corners, c.theme.accent);
            cv.polyline(&corners, .{ .color = c.theme.text });
        }
    }
};

pub fn main(_: std.process.Init) !void {
    _ = nanoui.web.registerBundledFonts();
    const state = try std.heap.wasm_allocator.create(State);
    state.* = .{};
    _ = try nanoui.web.mount(.init(state, State.view), .{ .allocator = counted });
    nanoui.web.run();
}
