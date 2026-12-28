//! A multiline field that does not wrap: a line ends at its newline, and the
//! field scrolls sideways after the caret.
const std = @import("std");
const ui = @import("ui.zig");
const testing = std.testing;

const long = "const answer = compute(first_argument, second_argument, third_argument, fourth_argument);";

const Source = struct {
    buf: ui.TextBuffer = .{},
    drawn: ui.TextFieldResult = .{},
    fn view(s: *Source, cx: *ui.Context) void {
        const box = ui.div(cx).column();
        defer box.end();
        s.drawn = ui.textField(cx, &s.buf, .{ .placeholder = "Source", .multiline = true, .wrap = false });
    }
};

test "a field that does not wrap keeps a long line whole and follows the caret along it" {
    var s: Source = .{};
    defer s.buf.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Source.view), .{});
    defer t.deinit();
    try t.clickText("Source");
    t.typeText(long ++ "\nshort");
    try testing.expectEqual(2, s.drawn.lines);
    const id = t.ctx.focused_text.?.id;
    // The caret is on the short line: back at the left.
    try testing.expectEqual(0, @import("scroll_x.zig").scrollOffset(&t.ctx, id, .x));
    t.key(.up);
    t.key(.end);
    try testing.expectEqual(long.len, t.ctx.focused_text.?.caret);
    const end = @import("scroll_x.zig").scrollOffset(&t.ctx, id, .x);
    try testing.expect(end > 100);
    // The caret is in view, at the right edge.
    const caret = t.ctx.focused_text.?.caret_rect;
    try testing.expect(caret.x > 200 and caret.x < 240);
    t.key(.home);
    try testing.expectEqual(0, @import("scroll_x.zig").scrollOffset(&t.ctx, id, .x));
    try testing.expectEqual(0, t.ctx.focused_text.?.caret);

    // Scrolled by hand, it stays until the caret moves, and a click lands on
    // the text shown.
    t.ctx.setScroll(id, .x, end);
    t.frame();
    t.frame();
    try testing.expectEqual(end, @import("scroll_x.zig").scrollOffset(&t.ctx, id, .x));
    const box = t.ctx.focused_text.?.caret_rect;
    t.click(150, box.y + box.h / 2);
    try testing.expect(t.ctx.focused_text.?.caret > long.len / 2);
}
