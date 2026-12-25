//! Fields whose text a browser must be able to read, and selectable text in a
//! list that scrolls, for the browser's own Copy.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const State = struct {
    name: ui.TextBuffer = .{},
    preset: ui.TextBuffer = .{},
    notes: ui.TextBuffer = .{},
    secret: ui.TextBuffer = .{},
    broken: ui.TextBuffer = .{},
    ready: bool = false,

    fn view(s: *State, c: *ui.Context) void {
        if (!s.ready) {
            s.preset.set("kept");
            s.broken.set("a\r\nbc");
            s.ready = true;
        }
        const root = ui.div(c).column().sizeFull().p(20).gap(8);
        defer root.end();
        _ = ui.textField(c, &s.name, .{ .label = "Name" });
        {
            // What the view holds, as against what the browser's editor says.
            const said = ui.div(c).h(16);
            defer said.end();
            ui.access.describe(c, said.index, .{ .role = .status });
            ui.label(c, c.print("[{s}]", .{s.name.text()}));
        }
        _ = ui.textField(c, &s.preset, .{ .label = "Preset" });
        _ = ui.textField(c, &s.notes, .{ .label = "Notes", .multiline = true });
        _ = ui.textField(c, &s.secret, .{ .label = "Secret", .password = true });
        _ = ui.textField(c, &s.broken, .{ .label = "Broken", .multiline = true });
        {
            // Something a resize changes, so the page gets a new frame.
            const size = ui.div(c).h(16);
            defer size.end();
            ui.access.describe(c, size.index, .{ .role = .status });
            ui.label(c, c.print("width {d}", .{c.size.w}));
        }
        {
            // A secret a view describes itself, with its value.
            const pin = ui.div(c).w(40).h(4);
            defer pin.end();
            ui.access.describe(c, pin.index, .{ .role = .text_field, .label = "PIN", .value = "hunter2", .password = true });
        }
        const list = ui.div(c).column().w(120).h(60).scrollY();
        defer list.end();
        c.nodes.items[list.index].style.selectable = true;
        for ([_][]const u8{ "first", "second", "", "fourth" }) |row| {
            const line = ui.div(c).h(20);
            defer line.end();
            ui.text(c, row, .{ .size = 12 });
        }
        ui.text(c, "a last paragraph, long enough that the box wraps it onto several lines", .{ .size = 12, .wrap = true });
    }
};

var state: State = .{};

pub fn main() !void {
    _ = nanoui.web.registerBundledFonts();
    _ = try nanoui.web.mount(.init(&state, State.view), .{});
    nanoui.web.run();
}
