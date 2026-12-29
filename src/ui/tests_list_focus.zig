//! A virtual list keeps the row with the keyboard built out of view.
const std = @import("std");
const ui = @import("ui.zig");
const testing = std.testing;

const Items = struct {
    /// The rows' names.
    ids: std.ArrayList(u64) = .empty,
    keyed: bool = true,
    pressed: u64 = 0,
    list: u64 = 0,
    built: usize = 0,

    fn keyOf(ctx: *const anyopaque, i: usize) u64 {
        const s: *const Items = @ptrCast(@alignCast(ctx));
        return s.ids.items[i];
    }

    fn view(s: *Items, c: *ui.Context) void {
        var rows = ui.list(c, .{ .count = s.ids.items.len, .row_height = 28, .row_key = if (s.keyed) .{ .ctx = s, .of = keyOf } else null });
        defer rows.end();
        s.list = c.node(rows.box).id;
        s.built = 0;
        while (rows.next()) |i| {
            s.built += 1;
            ui.row(c, .{ .height = .{ .px = 28 } });
            defer ui.end(c);
            if (ui.button(c, c.print("item {d}", .{s.ids.items[i]}), .{ .focusable = true }).clicked) s.pressed = s.ids.items[i];
        }
    }
};

fn start(s: *Items, t: *ui.Tester) !void {
    for (0..1000) |i| try s.ids.append(testing.allocator, i);
    try t.init(testing.allocator, .init(s, Items.view), .{ .width = 300, .height = 200 });
}

fn scrollFar(s: *Items, t: *ui.Tester) void {
    t.ctx.setScroll(s.list, .y, 10_000);
    t.frame();
    t.frame();
}

test "the focused row is built out of view, and Return and Tab work from it" {
    var s: Items = .{};
    defer s.ids.deinit(testing.allocator);
    var t: ui.Tester = undefined;
    try start(&s, &t);
    defer t.deinit();
    try t.clickText("item 3");
    s.pressed = 0;
    const focus = t.ctx.focus;
    scrollFar(&s, &t);
    try testing.expectEqual(focus, t.ctx.focus);
    // Only it and its neighbours besides the view's.
    try testing.expect(s.built < 30);
    t.key(.enter);
    try testing.expectEqual(3, s.pressed);
    // Tab and Shift+Tab step on, and on again.
    for ([_]u64{ 4, 5, 6 }) |want| {
        t.key(.tab);
        t.key(.enter);
        try testing.expectEqual(want, s.pressed);
    }
    for ([_]u64{ 5, 4, 3, 2 }) |want| {
        t.ctx.input.shift = true;
        t.key(.tab);
        t.ctx.input.shift = false;
        t.key(.enter);
        try testing.expectEqual(want, s.pressed);
    }
}

test "a focused row is followed as rows go, and lets the keyboard go when it does" {
    for ([_]bool{ true, false }) |keyed| {
        var s: Items = .{ .keyed = keyed };
        defer s.ids.deinit(testing.allocator);
        var t: ui.Tester = undefined;
        try start(&s, &t);
        defer t.deinit();
        try t.clickText("item 3");
        scrollFar(&s, &t);
        if (keyed) {
            _ = s.ids.orderedRemove(0);
            t.frame();
            s.pressed = 0;
            t.key(.enter);
            try testing.expectEqual(3, s.pressed);
            _ = s.ids.orderedRemove(2);
        } else s.ids.shrinkRetainingCapacity(2);
        t.frame();
        t.frame();
        try testing.expectEqual(0, t.ctx.focus);
    }
}
