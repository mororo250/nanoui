const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");

const Page = struct {
    id: u64 = 0,
    clicks: usize = 0,

    fn view(p: *Page, c: *ui.Context) void {
        const box = ui.div(c).column().w(100).h(100).scrollY();
        defer box.end();
        p.id = c.node(box.index).id;
        for (0..20) |i| {
            ui.key(c, c.print("row-{d}", .{i}));
            const row = ui.div(c).h(10).control();
            if (row.clicked()) p.clicks += 1;
            row.end();
        }
    }
};

test "a scrollbar thumb drag scrolls and its release is not a click" {
    var p: Page = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&p, Page.view), .{ .width = 200, .height = 120 });
    defer t.deinit();

    // 200 points of content in a 100-point view: the 50-point thumb has
    // 50 points of travel, so dragging 25 points scrolls 50 of 100.
    t.drag(96, 20, 96, 45);
    try testing.expectApproxEqAbs(@as(f32, 50), t.ctx.scroll.get(p.id) orelse 0, 0.001);
    try testing.expectEqual(@as(usize, 0), p.clicks);
}

test "a track press jumps to the pointer and its drag keeps scrolling" {
    var p: Page = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&p, Page.view), .{ .width = 200, .height = 120 });
    defer t.deinit();

    t.drag(96, 80, 96, 90);
    try testing.expectEqual(@as(f32, 100), t.ctx.scroll.get(p.id) orelse 0);
}

/// Scrolling boxes that take the pointer themselves: a box of one's own, and
/// multiline text fields, whose bars are drawn over them.
const Owner = struct {
    what: enum { box, field, wide_box, wide_field, covered } = .box,
    buf: ui.TextBuffer = .{},
    id: u64 = 0,
    presses: usize = 0,
    button_clicks: usize = 0,

    fn view(p: *Owner, c: *ui.Context) void {
        switch (p.what) {
            .field, .wide_field => {
                c.focus = c.peekId(null);
                const before: u32 = @intCast(c.nodes.items.len);
                _ = ui.textField(c, &p.buf, .{ .multiline = true, .max_lines = 4, .wrap = p.what == .field, .width = .{ .px = 100 } });
                p.id = c.node(before).id;
            },
            .box, .wide_box, .covered => {
                const around = ui.div(c).w(100).h(100);
                defer around.end();
                const wide = p.what == .wide_box;
                const box = ui.div(c).column().w(100).h(100).control();
                const style = &c.nodes.items[box.index].style;
                style.scroll = !wide;
                style.scroll_x = wide;
                p.id = c.node(box.index).id;
                if (c.interact(box.index, .{ .focusable = true }).pressed) p.presses += 1;
                const content = ui.div(c).w(if (wide) 300 else 50).h(if (wide) 50 else 300);
                content.end();
                box.end();
                if (p.what == .covered) {
                    const button = ui.div(c).absolute().offset(80, 30).w(20).h(40).control();
                    if (button.clicked()) p.button_clicks += 1;
                    button.end();
                }
            },
        }
    }

    fn start(p: *Owner, t: *ui.Tester) !void {
        try t.init(testing.allocator, .init(p, view), .{ .width = 200, .height = 200 });
        t.settle(1);
    }

    fn rect(p: *Owner, t: *ui.Tester) ui.Rect {
        return t.ctx.rects.get(p.id).?;
    }
};

const lines = "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve";

test "the bar of a box that takes the pointer is dragged, not pressed through to the box" {
    var p: Owner = .{};
    var t: ui.Tester = undefined;
    try p.start(&t);
    defer t.deinit();

    t.drag(96, 10, 96, 40);
    try testing.expect((t.ctx.scroll.get(p.id) orelse 0) > 50);
    try testing.expectEqual(@as(usize, 0), p.presses);
    // Off the bar the press is the box's, as before.
    t.click(40, 40);
    try testing.expect(p.presses > 0);
}

test "a text field's bar scrolls it and leaves the caret and selection" {
    var p: Owner = .{ .what = .field };
    p.buf.set(lines);
    defer p.buf.deinit();
    var t: ui.Tester = undefined;
    try p.start(&t);
    defer t.deinit();
    p.buf.want_selection = .{ 1, 3 };
    t.settle(1);

    const r = p.rect(&t);
    const before = t.ctx.scroll.get(p.id) orelse 0;
    const x = r.x + r.w - 4;
    // The track under the thumb, then the thumb back.
    t.drag(x, r.y + r.h - 4, x, r.y + r.h - 4);
    try testing.expect((t.ctx.scroll.get(p.id) orelse 0) > before);
    t.drag(x, r.y + r.h - 4, x, r.y - 40);
    try testing.expectEqual(@as(f32, 0), t.ctx.scroll.get(p.id).?);
    const f = t.ctx.focused_text.?;
    try testing.expectEqual(@as(usize, 1), f.anchor);
    try testing.expectEqual(@as(usize, 3), f.caret);
}

test "the horizontal bar is dragged the same way" {
    for ([_]bool{ false, true }) |field| {
        var p: Owner = .{ .what = if (field) .wide_field else .wide_box };
        p.buf.set("a line that is far wider than its field, so that it scrolls sideways\nshort");
        defer p.buf.deinit();
        var t: ui.Tester = undefined;
        try p.start(&t);
        defer t.deinit();
        if (field) {
            p.buf.want_selection = .{ 1, 3 };
            t.settle(1);
        }

        const r = p.rect(&t);
        const y = r.y + r.h - 4;
        const before = t.ctx.scroll_x.get(p.id) orelse 0;
        t.drag(r.x + 2, y, r.x + 22, y);
        const moved = t.ctx.scroll_x.get(p.id) orelse 0;
        try testing.expect(moved > before + 20);
        // Again from where the thumb now is, and past the track's end.
        t.drag(r.x + 22, y, r.x + 500, y);
        try testing.expect(t.ctx.scroll_x.get(p.id).? > moved);
        if (field) {
            try testing.expectEqual(@as(usize, 1), t.ctx.focused_text.?.anchor);
            try testing.expectEqual(@as(usize, 3), t.ctx.focused_text.?.caret);
        } else try testing.expectEqual(@as(usize, 0), p.presses);
    }
}

test "a control lying over an interactive box's bar keeps its press" {
    var p: Owner = .{ .what = .covered };
    var t: ui.Tester = undefined;
    try p.start(&t);
    defer t.deinit();

    t.click(96, 50);
    try testing.expectEqual(@as(usize, 1), p.button_clicks);
    try testing.expectEqual(@as(f32, 0), t.ctx.scroll.get(p.id) orelse 0);
}

test "a touch on an interactive box's bar is the box's" {
    var p: Owner = .{};
    var t: ui.Tester = undefined;
    try p.start(&t);
    defer t.deinit();
    t.ctx.input.touch = true;

    t.drag(96, 10, 96, 40);
    try testing.expectEqual(@as(f32, 0), t.ctx.scroll.get(p.id) orelse 0);
    try testing.expect(p.presses > 0);
}
