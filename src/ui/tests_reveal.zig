//! Controls scrolled out of view: published for the keyboard and scrolled to
//! as it reaches them. What is clipped without a scroll stays out.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");

const names = [_][]const u8{ "r0", "r1", "r2", "r3", "r4", "r5", "r6", "r7", "r8", "r9" };

const List = struct {
    fn view(_: *List, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        {
            const list = ui.div(c).column().w(200).h(60).scrollY();
            defer list.end();
            for (names) |name| _ = ui.button(c, name, .{ .focusable = true });
        }
        // Cut off by a box that does not scroll.
        const cut = ui.div(c).column().w(200).h(10).clip();
        defer cut.end();
        const spacer = ui.div(c).h(40);
        spacer.end();
        _ = ui.button(c, "never", .{ .focusable = true });
    }
};

fn find(items: []const ui.access.Element, label: []const u8) ?ui.access.Element {
    for (items) |it| if (std.mem.eql(u8, it.label, label)) return it;
    return null;
}

test "a control scrolled out of view is published, and the keyboard scrolls to it and back" {
    var list: List = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&list, List.view), .{ .width = 320, .height = 200 });
    defer t.deinit();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var items: std.ArrayList(ui.access.Element) = .empty;
    try ui.access.tree(&t.ctx, arena.allocator(), &items);

    const full = find(items.items, "r0").?.rect.h;
    const last = find(items.items, "r9").?;
    try testing.expect(last.rect.w <= 0 or last.rect.h <= 0);
    try testing.expectEqual(null, find(items.items, "never"));

    for ([_]struct { u64, []const u8 }{ .{ last.id, "r9" }, .{ find(items.items, "r0").?.id, "r0" } }) |step| {
        t.ctx.focus = step[0];
        t.ctx.focus_indicated = true;
        t.frame();
        t.frame();
        items.clearRetainingCapacity();
        try ui.access.tree(&t.ctx, arena.allocator(), &items);
        const shown = find(items.items, step[1]).?;
        // All of it, not an edge.
        try testing.expectEqual(full, shown.rect.h);
    }
}

const Popup = struct {
    page: u64 = 0,
    list: u64 = 0,
    rows: [names.len]u64 = undefined,

    fn view(s: *Popup, c: *ui.Context) void {
        s.page = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = 200 } }, "page");
        defer ui.end(c);
        const above = ui.div(c).h(150);
        above.end();
        {
            // Below the page's own box, whatever the page has scrolled.
            _ = c.open(.{ .absolute = true, .fixed = true, .layer = 1, .offset = .{ .x = 40, .y = 260 } }, "popup");
            defer c.end();
            s.list = ui.scrollBox(c, .{ .width = .{ .px = 100 }, .height = .{ .px = 60 } }, "options");
            defer ui.end(c);
            for (names, &s.rows) |name, *id| {
                const box = ui.div(c).size(100, 30).control();
                defer box.end();
                ui.label(c, name);
                id.* = c.interact(box.index, .{ .focusable = true }).id;
            }
        }
        const below = ui.div(c).h(600);
        below.end();
    }
};

test "the keyboard in a fixed panel scrolls the panel's list, not the page behind it" {
    var s: Popup = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Popup.view), .{ .width = 320, .height = 400 });
    defer t.deinit();
    ui.setScrollOffset(&t.ctx, s.page, .y, 100);
    t.settle(0.1);
    // The first row, in the list's view, and the last, which is not.
    t.ctx.focus_indicated = true;
    for ([_]usize{ 0, names.len - 1 }) |row| {
        t.ctx.focusId(s.rows[row]);
        t.settle(0.1);
        try testing.expectEqual(@as(f32, 100), ui.scrollOffset(&t.ctx, s.page, .y));
    }
    try testing.expectEqual(@as(f32, 240), ui.scrollOffset(&t.ctx, s.list, .y));
}
