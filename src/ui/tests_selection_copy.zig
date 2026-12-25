//! What Copy takes of selected text: all of it, as it was written, whatever
//! has scrolled out of view and wherever a line only wrapped.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");

const rows = [_][]const u8{ "one", "two", "", "four", "five", "six", "seven", "eight" };
const paragraph = "a paragraph too long for its box, so that it wraps\nonto more lines than it was written with";

const Page = struct {
    fn view(_: *Page, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        const list = ui.div(c).column().w(100).h(60).scrollY();
        defer list.end();
        for (rows) |row| {
            // The selectable box is inside one that is not, as a card's body is.
            const card = ui.div(c).column().wFull().h(20);
            defer card.end();
            const body = ui.div(c).column().wFull();
            defer body.end();
            c.nodes.items[body.index].style.selectable = true;
            ui.text(c, row, .{ .size = 12 });
        }
        // Further than paint looks past what is in view.
        const gap = ui.div(c).h(1000);
        gap.end();
        const last = ui.div(c).column().wFull();
        defer last.end();
        c.nodes.items[last.index].style.selectable = true;
        ui.text(c, paragraph, .{ .size = 12, .wrap = true });
    }
};

test "Copy takes selected text scrolled out of view, and breaks it only where it was written to" {
    var page: Page = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&page, Page.view), .{ .width = 320, .height = 200 });
    defer t.deinit();

    // From before the first row to the second.
    t.down(1, 5);
    t.move(26, 25);
    t.up();
    t.scroll(20, 20, -2000);
    t.frame();
    t.ctx.input.ops = &.{.{ .command = .copy }};
    t.frame();
    try testing.expectEqualStrings("one\ntwo", t.clipboard.items);

    // On to the paragraph's end, far below: the rows between go along.
    t.ctx.selection.clear();
    t.scroll(20, 20, 2000);
    t.frame();
    t.down(1, 5);
    t.scroll(20, 20, -2000);
    t.frame();
    t.move(99, 59);
    t.up();
    t.scroll(20, 20, 2000);
    t.frame();
    t.ctx.input.ops = &.{.{ .command = .copy }};
    t.frame();
    try testing.expectEqualStrings("one\ntwo\n\nfour\nfive\nsix\nseven\neight\n" ++ paragraph, t.clipboard.items);
}

test "Copy joins the lines a paragraph only wrapped onto" {
    var page: Page = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&page, Page.view), .{ .width = 320, .height = 200 });
    defer t.deinit();
    t.scroll(20, 20, -2000);
    t.frame();
    // Three clicks take a line; a drag over the whole box takes the paragraph.
    t.down(1, 1);
    t.move(99, 59);
    t.up();
    t.ctx.input.ops = &.{.{ .command = .copy }};
    t.frame();
    const written = std.mem.indexOf(u8, paragraph, "\n").?;
    try testing.expect(t.clipboard.items.len > written);
    try testing.expect(std.mem.endsWith(u8, paragraph, t.clipboard.items));
    try testing.expectEqual(1, std.mem.count(u8, t.clipboard.items, "\n"));
}
