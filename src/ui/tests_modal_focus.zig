//! `access.keepFocusInModal` keeps what a search of every box per focusable
//! id kept, on random trees: ids used twice, ids no box has, boxes with no
//! parent, and dialogs anywhere.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");
const none = @import("context.zig").none;

/// The search as it was: for each id, every box, and its way up to `root`.
fn search(c: *const ui.Context, root: u32, ids: []const u64, out: *std.ArrayList(u64)) !void {
    for (ids) |id| for (c.nodes.items, 0..) |n, i| {
        if (n.id != id or !ui.access.within(c, @intCast(i), root)) continue;
        try out.append(testing.allocator, id);
        break;
    };
}

fn view(_: *u8, _: *ui.Context) void {}

test "modal focus: one pass keeps the ids the search of every box kept, in order" {
    var state: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&state, view), .{ .width = 100, .height = 100 });
    defer t.deinit();
    const c = &t.ctx;
    var prng: std.Random.DefaultPrng = .init(0x666f637573);
    const r = prng.random();
    var expected: std.ArrayList(u64) = .empty;
    defer expected.deinit(testing.allocator);
    var dropped: usize = 0;
    var kept: usize = 0;
    for (0..2000) |_| {
        c.nodes.clearRetainingCapacity();
        c.a11y_items.clearRetainingCapacity();
        c.focusable_ids.clearRetainingCapacity();
        const count = r.intRangeAtMost(u32, 1, 60);
        // Few ids, so boxes share them and some are nobody's.
        const spread = r.intRangeAtMost(u64, 1, 80);
        for (0..count) |i| {
            const parent: u32 = if (i == 0 or r.uintLessThan(u8, 10) == 0) none else r.uintLessThan(u32, @intCast(i));
            try c.nodes.append(c.gpa, .{ .id = r.uintLessThan(u64, spread), .parent = parent, .style = .{}, .content = .none });
        }
        for (0..r.intRangeAtMost(u8, 1, 3)) |_| {
            const at = r.uintLessThan(u32, count);
            try c.a11y_items.append(c.gpa, .{ .id = c.nodes.items[at].id, .node_index = at, .role = .dialog, .label = "", .modal = true });
        }
        for (0..r.uintLessThan(u8, 40)) |_| try c.focusable_ids.append(c.gpa, r.uintLessThan(u64, spread + 4));
        const before = c.focusable_ids.items.len;
        expected.clearRetainingCapacity();
        try search(c, ui.access.modalRoot(c).?, c.focusable_ids.items, &expected);
        ui.access.keepFocusInModal(c);
        try testing.expectEqualSlices(u64, expected.items, c.focusable_ids.items);
        kept += expected.items.len;
        dropped += before - expected.items.len;
    }
    // The trees exercise both answers.
    try testing.expect(kept > 1000 and dropped > 1000);
    c.nodes.clearRetainingCapacity();
    c.a11y_items.clearRetainingCapacity();
}
