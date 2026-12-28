//! What a password leaves in memory: nothing, once replaced, cleared or freed.
const std = @import("std");
const ui = @import("ui.zig");
const secret = @import("secret.zig");
const testing = std.testing;

const word = "hunter2-Sesame";

/// Looks at each block before it goes back to the testing allocator.
const Watch = struct {
    /// Blocks must be all zeros; else only free of `word`.
    zeros: bool,
    freed: usize = 0,
    dirty: usize = 0,

    fn allocator(w: *Watch) std.mem.Allocator {
        return .{ .ptr = w, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(_: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const got = testing.allocator.rawAlloc(len, alignment, ra) orelse return null;
        @memset(got[0..len], 0);
        return got;
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const w: *Watch = @ptrCast(@alignCast(ctx));
        w.freed += 1;
        const bad = if (w.zeros) !std.mem.allEqual(u8, memory, 0) else std.mem.indexOf(u8, memory, word) != null;
        if (bad) w.dirty += 1;
        testing.allocator.rawFree(memory, alignment, ra);
    }
};

fn spare(b: *const ui.TextBuffer) []const u8 {
    return b.buf.allocatedSlice()[b.buf.items.len..];
}

test "a text buffer zeroes what it grows out of, shrinks from, clears and frees" {
    var watch: Watch = .{ .zeros = true };
    var b: ui.TextBuffer = .{ .child = watch.allocator() };
    b.set(word);
    for (0..200) |_| _ = b.insert(b.text().len, word); // grows several times
    b.remove(3, b.text().len);
    try testing.expect(std.mem.indexOf(u8, spare(&b), "Sesame") == null);
    b.set(word);
    b.set(b.text()[0..3]); // a trim of its own text, in place
    try testing.expect(std.mem.indexOf(u8, spare(&b), "Sesame") == null);
    b.set(word);
    b.clear();
    try testing.expect(std.mem.indexOf(u8, b.buf.allocatedSlice(), "Sesame") == null);
    b.set(word);
    b.deinit();
    try testing.expect(watch.freed > 2);
    try testing.expectEqual(0, watch.dirty);
}

test "the zeroing allocator zeroes what a list grows out of and frees" {
    var watch: Watch = .{ .zeros = true };
    const child = watch.allocator();
    const gpa = secret.allocator(&child);
    var list: std.ArrayList(u8) = .empty;
    for (0..50) |_| try list.appendSlice(gpa, word);
    list.shrinkAndFree(gpa, 5);
    list.deinit(gpa);
    try testing.expect(watch.freed > 2);
    try testing.expectEqual(0, watch.dirty);
}

const Form = struct {
    name: ui.TextBuffer,
    reveal: bool = false,
    keys: ui.Keymap = .system,
    fn view(s: *Form, cx: *ui.Context) void {
        _ = ui.textField(cx, &s.name, .{ .placeholder = "Password", .password = !s.reveal, .keys = s.keys });
    }
};

test "a password field keeps no undo history, and leaves nothing of the password behind" {
    var watch: Watch = .{ .zeros = false };
    {
        var s: Form = .{ .name = .{} };
        defer s.name.deinit();
        var t: ui.Tester = undefined;
        try t.init(watch.allocator(), .init(&s, Form.view), .{});
        defer t.deinit();
        try t.clickText("Password");
        t.typeText(word);
        const id = t.ctx.focused_text.?.id;
        const e = t.ctx.edits.getPtr(id).?;
        try testing.expect(!e.undo.canUndo() and !e.undo.started);
        _ = t.shortcut(.{ .key = 'z', .cmd = true });
        try testing.expectEqualStrings(word, s.name.text());

        // The frame's copy goes when the next frame is built.
        const held = t.ctx.focused_text.?.text;
        try testing.expectEqualStrings(word, held);
        s.name.clear();
        t.frame();
        try testing.expect(std.mem.indexOf(u8, held, "Sesame") == null);

        // Shown, it has a history; hidden again, that goes.
        s.reveal = true;
        t.frame();
        t.typeText(word);
        try testing.expect(t.ctx.edits.getPtr(id).?.undo.canUndo());
        s.reveal = false;
        t.frame();
        try testing.expect(!t.ctx.edits.getPtr(id).?.undo.canUndo());
    }
    try testing.expect(watch.freed > 0);
    try testing.expectEqual(0, watch.dirty);
}

test "a password field's Emacs keys keep no killed text" {
    var s: Form = .{ .name = .{}, .keys = .emacs };
    defer s.name.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Form.view), .{});
    defer t.deinit();
    try t.clickText("Password");
    t.typeText(word);
    _ = t.shortcut(.{ .key = 'a', .ctrl = true });
    _ = t.shortcut(.{ .key = 'k', .ctrl = true });
    try testing.expectEqualStrings("", s.name.text());
    const keys = &t.ctx.edits.getPtr(t.ctx.focused_text.?.id).?.keys;
    try testing.expectEqual(0, keys.ring_count);
    try testing.expect(std.mem.indexOf(u8, std.mem.asBytes(&keys.ring), "Sesame") == null);
}
