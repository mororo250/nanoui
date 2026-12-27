//! The memory of a frame: a frame like the last asks for none, and a huge one
//! does not keep its own for good.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");
const memory = @import("frame_memory.zig");

const Page = struct {
    bytes: usize = 0,

    fn view(p: *Page, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        for (0..100) |i| ui.label(c, c.print("Row {d}", .{i}));
        // Raw: a safe build would fill it. In pieces, as a frame's memory comes.
        for (0..8) |_| _ = c.alloc().rawAlloc(p.bytes / 8, .of(u64), @returnAddress()) orelse @panic("OOM");
    }
};

fn expectSteady(bytes: usize) !void {
    var counted: testing.FailingAllocator = .init(testing.allocator, .{});
    var page: Page = .{ .bytes = bytes };
    var t: ui.Tester = undefined;
    try t.init(counted.allocator(), .init(&page, Page.view), .{});
    defer t.deinit();
    for (0..3) |_| t.frame();
    const before = counted;
    for (0..3 * memory.run) |_| t.frame();
    try testing.expectEqual(before.alloc_index, counted.alloc_index);
    try testing.expectEqual(before.resize_index, counted.resize_index);
    try testing.expectEqual(before.deallocations, counted.deallocations);
}

test "a frame like the last asks for no memory" {
    try expectSteady(1 << 20);
}

test "a frame like the last asks for no memory, however large" {
    try expectSteady(3 * memory.floor);
}

test "a huge frame's memory is given back once a run of frames has not used it" {
    var page: Page = .{ .bytes = 5 * memory.floor };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&page, Page.view), .{});
    defer t.deinit();
    t.frame();
    const huge = t.ctx.arena.queryCapacity();
    try testing.expect(huge >= 5 * memory.floor);
    page.bytes = 8;
    // One like it may follow soon.
    for (0..10) |_| t.frame();
    try testing.expect(t.ctx.arena.queryCapacity() >= huge);
    for (0..2 * memory.run) |_| t.frame();
    try testing.expect(t.ctx.arena.queryCapacity() <= memory.floor);
}
