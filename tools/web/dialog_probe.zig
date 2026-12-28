//! A modal dialog with what an editor puts in one: a choice whose list hangs
//! past the dialog's edge, a search field, a disabled button and buttons the
//! view moves the keyboard to.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const names = [_][]const u8{ "Alpha", "Beta" };

const State = struct {
    query: ui.TextBuffer = .{},
    open: bool = false,
    list: bool = false,
    chosen: usize = 0,
    /// The row of the list that Down moved to.
    active: usize = 0,
    /// The last of Ctrl or Cmd with S or N that was offered to the view.
    offered: enum { nothing, saved, new } = .nothing,
    /// Where the view moves the keyboard on its next frame.
    focus: enum { none, cancel, option, choice, ask } = .none,

    fn view(s: *State, c: *ui.Context) void {
        if (c.shortcut(.{ .key = 's', .ctrl = true }) or c.shortcut(.{ .key = 's', .cmd = true })) {
            s.offered = .saved;
            c.changed = true;
        }
        if (c.shortcut(.{ .key = 'n', .ctrl = true }) or c.shortcut(.{ .key = 'n', .cmd = true })) {
            s.offered = .new;
            c.changed = true;
        }
        const root = ui.div(c).column().sizeFull().p(20).gap(8);
        defer root.end();
        if (ui.button(c, "Ask", .{ .focusable = true }).clicked) {
            s.open = true;
            s.focus = .cancel;
            c.changed = true;
        }
        s.take(c, .ask);
        if (!s.open) return;
        const box = ui.div(c).fixed().layer(100).offset(40, 60).size(240, 150).column().p(8).gap(6).bg(c.theme.surface).clip();
        defer box.end();
        ui.access.describe(c, box.index, .{ .role = .dialog, .label = "Discard changes", .modal = true });
        const choice = ui.div(c).w(160).h(24).control();
        ui.label(c, names[s.chosen]);
        ui.access.describe(c, choice.index, .{ .role = .combobox, .label = "Kind", .value = names[s.chosen], .expanded = s.list });
        if (c.interact(choice.index, .{ .focusable = true }).clicked) {
            s.list = true;
            s.active = s.chosen;
            s.focus = .option;
            c.changed = true;
        }
        s.take(c, .choice);
        choice.end();
        _ = ui.textField(c, &s.query, .{ .label = "Query" });
        ui.access.state(c, c.a11y_items.items[c.a11y_items.items.len - 1].id, .{ .search = true });
        {
            // The browser's editor does not mirror the text; this line says it.
            const said = ui.div(c).h(16);
            defer said.end();
            ui.access.describe(c, said.index, .{ .role = .status });
            if (s.query.text().len > 0) ui.label(c, if (s.offered != .nothing) c.print("{t} {s}", .{ s.offered, s.query.text() }) else s.query.text());
        }
        {
            const row = ui.div(c).row().gap(6);
            defer row.end();
            // Only under the list, so that Tab goes round as before without it.
            if (s.list) attach(c);
            _ = ui.button(c, "Delete", .{ .disabled = true });
            if (ui.button(c, "Cancel", .{ .focusable = true }).clicked) {
                s.open = false;
                s.focus = .ask;
                c.changed = true;
            }
            s.take(c, .cancel);
        }
        if (s.list) s.options(c);
    }

    /// A button that opens the browser's file dialog.
    fn attach(c: *ui.Context) void {
        const box = ui.div(c).w(64).h(24).control();
        defer box.end();
        ui.label(c, "Attach");
        ui.access.describe(c, box.index, .{ .role = .button, .label = "Attach" });
        _ = c.interact(box.index, .{});
        nanoui.file_picker.bind(c, box.index, .{}, null, ignore) catch |err| std.log.warn("attach: {t}", .{err});
    }

    fn ignore(_: ?*anyopaque, _: nanoui.file_picker.Result) void {}

    /// Gives the keyboard to the element just built, if it is the one asked for.
    fn take(s: *State, c: *ui.Context, what: @TypeOf(s.focus)) void {
        if (s.focus != what) return;
        s.focus = .none;
        c.focus = c.a11y_items.items[c.a11y_items.items.len - 1].id;
        c.changed = true;
    }

    fn options(s: *State, c: *ui.Context) void {
        // Over the search field and the row of buttons.
        const list = ui.div(c).fixed().layer(101).offset(48, 96).column().w(160).bg(c.theme.surface).occlude();
        defer list.end();
        ui.access.describe(c, list.index, .{ .role = .menu, .label = "Kinds" });
        if (c.shortcut(.{ .key = ui.Shortcut.down })) {
            s.active = (s.active + 1) % names.len;
            s.focus = .option;
            c.changed = true;
        }
        for (names, 0..) |name, k| {
            const item = ui.div(c).h(40).control();
            defer item.end();
            ui.label(c, name);
            ui.access.describe(c, item.index, .{ .role = .menu_item, .label = name });
            if (c.interact(item.index, .{ .focusable = true }).clicked) {
                s.chosen = k;
                s.list = false;
                s.focus = .choice;
                c.changed = true;
            }
            if (k == s.active) s.take(c, .option);
        }
    }
};

var state: State = .{};

pub fn main() !void {
    _ = nanoui.web.registerBundledFonts();
    _ = try nanoui.web.mount(.init(&state, State.view), .{});
    nanoui.web.run();
}
