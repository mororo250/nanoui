//! One view with what a browser test reads off the page: the cursor over a
//! splitter, a button, a text field and nothing, and the roles and states of
//! a menu, a dialog, an invalid field and a status.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const State = struct {
    name: ui.TextBuffer = .{},
    open: bool = false,
    saved: bool = false,
    wrap: bool = false,

    fn view(s: *State, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().p(20).gap(8);
        defer root.end();
        const opener = ui.div(c).w(80).h(24).control();
        ui.label(c, "File");
        ui.access.describe(c, opener.index, .{ .role = .menu_button, .label = "File", .expanded = s.open });
        if (c.interact(opener.index, .{ .focusable = true }).clicked) {
            s.open = !s.open;
            c.changed = true;
        }
        opener.end();
        const splitter = ui.div(c).w(200).h(8).bg(c.theme.border);
        if (c.interact(splitter.index, .{}).hovered) c.cursor = .resize_left_right;
        splitter.end();
        _ = ui.textField(c, &s.name, .{ .placeholder = "Name" });
        const field = c.a11y_items.items[c.a11y_items.items.len - 1].id;
        ui.access.state(c, field, .{ .invalid = s.name.text().len == 0, .hint = if (s.name.text().len == 0) "A name is needed" else "" });
        const dialog = ui.div(c).column().w(200).p(8);
        ui.access.describe(c, dialog.index, .{ .role = .dialog, .label = "Discard changes" });
        _ = ui.button(c, "Discard", .{});
        dialog.end();
        const status = ui.div(c).w(200).h(20);
        ui.access.describe(c, status.index, .{ .role = .status });
        if (s.saved) ui.label(c, "Saved");
        status.end();
        // Last, as an overlay is, so that opening it renumbers nothing.
        if (s.open) menu(s, c);
    }

    fn menu(s: *State, c: *ui.Context) void {
        const list = ui.div(c).column().w(120);
        defer list.end();
        ui.access.describe(c, list.index, .{ .role = .menu, .label = "File" });
        {
            const wrap = ui.div(c).h(24).control();
            defer wrap.end();
            ui.label(c, "Wrap");
            ui.access.describe(c, wrap.index, .{ .role = .menu_item_checkbox, .label = "Wrap", .selected = s.wrap });
            if (c.interact(wrap.index, .{ .focusable = true }).clicked) {
                s.wrap = !s.wrap;
                c.changed = true;
            }
        }
        {
            const sans = ui.div(c).h(24).control();
            defer sans.end();
            ui.label(c, "Sans");
            ui.access.describe(c, sans.index, .{ .role = .menu_item_radio, .label = "Sans", .selected = true });
        }
        const item = ui.div(c).h(24).control();
        defer item.end();
        ui.label(c, "Save");
        ui.access.describe(c, item.index, .{ .role = .menu_item, .label = "Save" });
        if (c.interact(item.index, .{ .focusable = true }).clicked) {
            s.saved = true;
            s.open = false;
            c.changed = true;
        }
    }
};

var state: State = .{};

pub fn main() !void {
    _ = nanoui.web.registerBundledFonts();
    _ = try nanoui.web.mount(.init(&state, State.view), .{});
    nanoui.web.run();
}
