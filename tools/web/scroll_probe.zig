//! Lists longer than the screen, on the page and in a modal dialog, and a
//! button clipped by a box that does not scroll.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const State = struct {
    open: bool = false,
    /// Rows and items pressed so far.
    pressed: u32 = 0,

    fn view(s: *State, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().p(20).gap(8);
        defer root.end();
        if (ui.button(c, "Open", .{ .focusable = true }).clicked) {
            s.open = true;
            c.changed = true;
        }
        if (!s.open) s.rows(c, "Row");
        {
            const cut = ui.div(c).column().w(200).h(10).clip();
            defer cut.end();
            const spacer = ui.div(c).h(40);
            spacer.end();
            _ = ui.button(c, "Never", .{ .focusable = true });
        }
        _ = ui.button(c, "After", .{ .focusable = true });
        ui.text(c, c.print("Pressed {d}", .{s.pressed}), .{});
        if (!s.open) return;
        const box = ui.div(c).fixed().layer(100).offset(40, 40).size(240, 200).column().p(8).bg(c.theme.surface).clip();
        defer box.end();
        ui.access.describe(c, box.index, .{ .role = .dialog, .label = "Long", .modal = true });
        s.rows(c, "Item");
    }

    /// Thirty buttons in a box that shows three.
    fn rows(s: *State, c: *ui.Context, comptime name: []const u8) void {
        const list = ui.div(c).column().w(200).h(100).scrollY();
        defer list.end();
        for (1..31) |i| if (ui.button(c, c.print(name ++ " {d}", .{i}), .{ .focusable = true }).clicked) {
            s.pressed += 1;
            c.changed = true;
        };
    }
};

var state: State = .{};

pub fn main() !void {
    _ = nanoui.web.registerBundledFonts();
    _ = try nanoui.web.mount(.init(&state, State.view), .{});
    nanoui.web.run();
}
