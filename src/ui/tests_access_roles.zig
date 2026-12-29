//! Menus, dialogs, live text and the states a form needs.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");

const Form = struct {
    name: ui.TextBuffer = .{},
    note: ui.TextBuffer = .{},
    said: []const u8 = "",

    fn view(f: *Form, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().p(8).gap(4);
        defer root.end();
        const opener = ui.div(c).w(80).h(24).control();
        ui.label(c, "File");
        ui.access.describe(c, opener.index, .{ .role = .menu_button, .label = "File", .expanded = true });
        opener.end();
        {
            const menu = ui.div(c).column().w(120);
            defer menu.end();
            ui.access.describe(c, menu.index, .{ .role = .menu, .label = "File menu" });
            const item = ui.div(c).h(24).control();
            defer item.end();
            ui.label(c, "Save");
            ui.access.describe(c, item.index, .{ .role = .menu_item, .label = "Save" });
        }
        {
            const menu = ui.div(c).column().w(120);
            defer menu.end();
            ui.access.describe(c, menu.index, .{ .role = .menu, .label = "View menu" });
            for ([_]ui.access.Role{ .menu_item_checkbox, .menu_item_radio }, [_][]const u8{ "Map", "Compact" }) |role, label| {
                const item = ui.div(c).size(120, 24).control();
                defer item.end();
                ui.access.describe(c, item.index, .{ .role = role, .label = label, .selected = role == .menu_item_radio });
            }
        }
        {
            const dialog = ui.div(c).column().w(200);
            defer dialog.end();
            ui.access.describe(c, dialog.index, .{ .role = .dialog, .label = "Discard changes" });
            _ = ui.textField(c, &f.name, .{ .placeholder = "Name" });
            const field = c.a11y_items.items[c.a11y_items.items.len - 1].id;
            ui.access.state(c, field, .{ .invalid = true, .hint = "A name is needed" });
        }
        {
            const side = ui.div(c).column().w(200);
            defer side.end();
            ui.access.describe(c, side.index, .{ .role = .complementary, .label = "Inspector" });
            _ = ui.textArea(c, &f.note, .{ .placeholder = "Note" });
        }
        {
            // Nameless, a landmark takes no text beside it for its name.
            const line = ui.div(c).row().gap(4);
            defer line.end();
            ui.label(c, "Beside");
            const main = ui.div(c).column().w(100);
            defer main.end();
            ui.access.describe(c, main.index, .{ .role = .main });
            const rows = ui.div(c).column();
            defer rows.end();
            ui.access.describe(c, rows.index, .{ .role = .item_list });
            const row = ui.div(c).column();
            defer row.end();
            ui.access.describe(c, row.index, .{ .role = .list_item });
            ui.label(c, "Entry");
        }
        ui.label(c, "Before the status");
        const status = ui.div(c);
        defer status.end();
        ui.access.describe(c, status.index, .{ .role = .status });
        if (f.said.len > 0) ui.label(c, f.said);
    }
};

test "a menu, a dialog, an invalid field and a status are told apart, with their states" {
    var f: Form = .{};
    defer f.name.deinit();
    defer f.note.deinit();
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Form.view), .{ .width = 320, .height = 400 });
    defer t.deinit();

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var items: std.ArrayList(ui.access.Element) = .empty;
    try ui.access.tree(&t.ctx, arena.allocator(), &items);
    const e = items.items;
    const roles = [_]ui.access.Role{ .menu_button, .menu, .menu_item, .menu, .menu_item_checkbox, .menu_item_radio, .dialog, .text_field, .complementary, .text_field, .static_text, .main, .item_list, .list_item, .static_text, .static_text, .status };
    try testing.expectEqual(roles.len, e.len);
    for (e, roles) |element, role| try testing.expectEqual(role, element.role);
    try testing.expectEqual(true, e[0].expanded);
    try testing.expectEqual(null, e[2].expanded);
    try testing.expectEqual(e[1].id, e[2].container);
    try testing.expectEqual(e[3].id, e[4].container);
    try testing.expectEqual(e[3].id, e[5].container);
    try testing.expect(!e[4].selected and e[5].selected);
    try testing.expectEqual(e[6].id, e[7].container);
    try testing.expect(e[7].invalid and !e[2].invalid);
    try testing.expectEqualStrings("A name is needed", e[7].hint);
    // Empty, it is there all the same and takes no caption for its text.
    try testing.expectEqualStrings("", e[16].label);
    try testing.expectEqualStrings("Before the status", e[15].label);
    try testing.expectEqual(e[8].id, e[9].container);
    try testing.expectEqualStrings("Name", e[7].placeholder);
    try testing.expectEqualStrings("Note", e[9].placeholder);
    try testing.expectEqualStrings("Beside", e[10].label);
    try testing.expectEqualStrings("", e[11].label);
    for (12..15) |k| try testing.expectEqual(e[k - 1].id, e[k].container);

    f.said = "Saved";
    t.frame();
    items.clearRetainingCapacity();
    try ui.access.tree(&t.ctx, arena.allocator(), &items);
    try testing.expectEqual(roles.len, items.items.len);
    try testing.expectEqualStrings("Saved", items.items[16].label);
    try testing.expectEqual(e[16].id, items.items[16].id);
}
