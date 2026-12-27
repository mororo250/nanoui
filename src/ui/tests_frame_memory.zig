//! The memory of a frame: a frame like the last asks for none, and a huge one
//! does not keep its own.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");
const kept = @import("context_hooks.zig").kept_frame_memory.retain_with_limit;

const Page = struct {
    bytes: usize = 0,

    fn view(p: *Page, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        for (0..100) |i| ui.label(c, c.print("Row {d}", .{i}));
        _ = c.alloc().alloc(u8, p.bytes) catch @panic("OOM");
    }
};

test "a frame like the last asks for no memory" {
    var counted: testing.FailingAllocator = .init(testing.allocator, .{});
    var page: Page = .{ .bytes = 1 << 20 };
    var t: ui.Tester = undefined;
    try t.init(counted.allocator(), .init(&page, Page.view), .{});
    defer t.deinit();
    for (0..3) |_| t.frame();
    const before = counted;
    for (0..10) |_| t.frame();
    try testing.expectEqual(before.alloc_index, counted.alloc_index);
    try testing.expectEqual(before.resize_index, counted.resize_index);
    try testing.expectEqual(before.deallocations, counted.deallocations);
}

test "a huge frame's memory is given back" {
    var page: Page = .{ .bytes = 3 * kept };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&page, Page.view), .{});
    defer t.deinit();
    t.frame();
    try testing.expect(t.ctx.arena.queryCapacity() >= 3 * kept);
    page.bytes = 1;
    t.frame();
    try testing.expect(t.ctx.arena.queryCapacity() <= kept);
}
