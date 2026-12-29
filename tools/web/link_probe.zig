//! A link with an address, in a scrolling page, and a button that puts a box
//! over it. A line says what the view was told.
const nanoui = @import("nanoui");
const ui = nanoui.ui;

const State = struct {
    followed: u32 = 0,
    covered: bool = false,
    /// The presses the box over the link took.
    pressed: u32 = 0,

    fn view(s: *State, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().p(20).gap(8).scrollY();
        defer root.end();
        var hovered = false;
        {
            const link = ui.div(c).w(160).h(24).control();
            defer link.end();
            const it = c.interact(link.index, .{ .focusable = true });
            ui.access.describe(c, link.index, .{ .role = .link, .label = "Run 7", .href = "?run=7" });
            if (it.clicked) {
                s.followed += 1;
                c.changed = true;
            }
            if (it.hovered) c.cursor = .hand;
            hovered = it.hovered;
            ui.label(c, "Run 7");
        }
        if (ui.button(c, "Cover", .{ .focusable = true }).clicked) {
            s.covered = !s.covered;
            c.changed = true;
        }
        {
            const said = ui.div(c).h(16);
            defer said.end();
            ui.access.describe(c, said.index, .{ .role = .status });
            ui.label(c, c.print("followed {d}, covered {d}{s}", .{ s.followed, s.pressed, if (hovered) ", hovered" else "" }));
        }
        ui.div(c).h(800).end();
        if (s.covered) {
            const box = ui.div(c).fixed().layer(100).offset(10, 10).size(100, 30).bg(c.theme.surface).occlude();
            defer box.end();
            if (c.interact(box.index, .{}).clicked) {
                s.pressed += 1;
                c.changed = true;
            }
        }
    }
};

var state: State = .{};

pub fn main() !void {
    _ = nanoui.web.registerBundledFonts();
    _ = try nanoui.web.mount(.init(&state, State.view), .{});
    nanoui.web.run();
}
