//! Home, End and Command's arrows, to a line's or the text's edge, in text
//! fields and a text area, through the Tester.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");

const Field = struct {
    buf: ui.TextBuffer = .{},
    opts: ui.TextFieldOptions = .{},
    area: bool = false,
    fn view(f: *@This(), c: *ui.Context) void {
        ui.column(c, .{ .padding = .all(10) });
        defer ui.end(c);
        c.focus = c.peekId(null);
        if (f.area) {
            _ = ui.textArea(c, &f.buf, .{ .width = f.opts.width });
        } else _ = ui.textField(c, &f.buf, f.opts);
    }
};

const Mods = struct { shift: bool = false, ctrl: bool = false, cmd: bool = false };

fn press(t: *ui.Tester, key: @import("input.zig").Key, mods: Mods) void {
    t.setMods(.{ .shift = mods.shift, .ctrl = mods.ctrl, .cmd = mods.cmd });
    t.key(key);
    t.setMods(.{});
}

fn expectSelection(t: *ui.Tester, anchor: usize, caret: usize) !void {
    const f = t.ctx.focused_text.?;
    try testing.expectEqual(anchor, f.anchor);
    try testing.expectEqual(caret, f.caret);
}

fn place(f: *Field, t: *ui.Tester, at: usize) void {
    f.buf.want_caret = at;
    t.frame();
}

fn start(f: *Field, t: *ui.Tester, text: []const u8) !void {
    f.buf.set(text);
    try t.init(testing.allocator, .init(f, Field.view), .{ .width = 400, .height = 300 });
    t.settle(1);
}

test "Home, End and Command's arrows go to a single line's edges, with Shift selecting" {
    const text = "hello brave world";
    for ([_]ui.Keymap{ .system, .emacs, .vim }) |keymap| {
        var f: Field = .{ .opts = .{ .keys = keymap } };
        defer f.buf.deinit();
        var t: ui.Tester = undefined;
        try start(&f, &t, text);
        defer t.deinit();
        for ([_]struct { @import("input.zig").Key, Mods, usize }{
            .{ .home, .{}, 0 },               .{ .end, .{}, text.len },
            .{ .home, .{ .ctrl = true }, 0 }, .{ .end, .{ .ctrl = true }, text.len },
            .{ .left, .{ .cmd = true }, 0 },  .{ .right, .{ .cmd = true }, text.len },
            .{ .up, .{ .cmd = true }, 0 },    .{ .down, .{ .cmd = true }, text.len },
        }) |case| {
            const key, var mods, const want = case;
            place(&f, &t, 8);
            press(&t, key, mods);
            try expectSelection(&t, want, want);
            place(&f, &t, 8);
            mods.shift = true;
            press(&t, key, mods);
            try expectSelection(&t, 8, want);
        }
        try testing.expectEqualStrings(text, f.buf.text());
    }
}

test "a wrapped field's and a text area's line edges are its row's, the text's with Control" {
    // Words, then a word too long for a row, which wraps inside itself.
    const text = "aaaa bbbb cccc dddd eeee ffff " ++ @as([60]u8, @splat('x')) ++ "\nlast";
    for ([_]bool{ false, true }) |area| {
        var f: Field = .{ .area = area, .opts = .{ .multiline = true, .width = .{ .px = 120 } } };
        defer f.buf.deinit();
        var t: ui.Tester = undefined;
        try start(&f, &t, text);
        defer t.deinit();

        place(&f, &t, 2);
        press(&t, .end, .{});
        const first_end = t.ctx.focused_text.?.caret;
        try testing.expect(first_end > 2 and first_end < 30);
        // Again, and back: the same row.
        press(&t, .right, .{ .cmd = true });
        try expectSelection(&t, first_end, first_end);
        press(&t, .home, .{ .shift = true });
        try expectSelection(&t, first_end, 0);

        // Inside the long word, a row's end is the next row's start.
        place(&f, &t, 32);
        press(&t, .end, .{});
        const end = t.ctx.focused_text.?.caret;
        try testing.expect(end > 32 and end < 90);
        press(&t, .end, .{});
        try expectSelection(&t, end, end);
        press(&t, .home, .{ .shift = true });
        try testing.expectEqual(end, t.ctx.focused_text.?.anchor);
        const row_start = t.ctx.focused_text.?.caret;
        try testing.expect(row_start >= 30 and row_start <= 32);
        // ↑ from a row's end leaves that row, not the one after.
        place(&f, &t, 32);
        press(&t, .end, .{});
        press(&t, .up, .{});
        try testing.expect(t.ctx.focused_text.?.caret <= row_start);

        press(&t, .home, .{ .ctrl = true });
        try expectSelection(&t, 0, 0);
        press(&t, .end, .{ .ctrl = true, .shift = true });
        try expectSelection(&t, 0, text.len);
        press(&t, .up, .{ .cmd = true });
        try expectSelection(&t, 0, 0);
        press(&t, .down, .{ .cmd = true });
        try expectSelection(&t, text.len, text.len);

        // An input method's command (AppKit's) means the same.
        place(&f, &t, 2);
        t.textOps(&.{.{ .command = .move_line_end }});
        try expectSelection(&t, first_end, first_end);
    }
}

test "an unwrapped field's line edges are its newlines" {
    const long = @as([20]u8, @splat('w')) ++ " word word word word word word word word end";
    var f: Field = .{ .opts = .{ .multiline = true, .wrap = false, .width = .{ .px = 120 } } };
    defer f.buf.deinit();
    var t: ui.Tester = undefined;
    try start(&f, &t, long ++ "\nshort");
    defer t.deinit();
    place(&f, &t, 40);
    press(&t, .end, .{ .shift = true });
    try expectSelection(&t, 40, long.len);
    press(&t, .left, .{ .cmd = true });
    try expectSelection(&t, 0, 0);
    press(&t, .down, .{ .cmd = true, .shift = true });
    try expectSelection(&t, 0, long.len + 6);
}

test "a password's words and lines do not show: every edge is the text's" {
    const text = "one two three";
    for ([_]bool{ false, true }) |multiline| {
        var f: Field = .{ .opts = .{ .password = true, .multiline = multiline } };
        defer f.buf.deinit();
        var t: ui.Tester = undefined;
        try start(&f, &t, text);
        defer t.deinit();
        place(&f, &t, 5);
        press(&t, .end, .{ .shift = true });
        try expectSelection(&t, 5, text.len);
        place(&f, &t, 5);
        press(&t, .home, .{ .shift = true });
        try expectSelection(&t, 5, 0);
        place(&f, &t, 5);
        press(&t, .left, .{ .ctrl = true });
        try expectSelection(&t, 0, 0);
        place(&f, &t, 5);
        press(&t, .right, .{ .ctrl = true, .shift = true });
        try expectSelection(&t, 5, text.len);
        // A double click selects it all, not a word.
        const r = t.ctx.focused_text.?.caret_rect;
        t.doubleClick(r.x - 20, r.y + r.h / 2);
        try expectSelection(&t, 0, text.len);
        place(&f, &t, 5);
        press(&t, .backspace, .{ .ctrl = true });
        try testing.expectEqualStrings("wo three", f.buf.text());
    }
}
