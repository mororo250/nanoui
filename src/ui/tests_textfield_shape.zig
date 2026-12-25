//! A password's bullets and a field's corners.
const std = @import("std");
const testing = std.testing;
const ui = @import("ui.zig");

const letters: [100][2]u8 = @splat("é".*);
const bullets: [100][3]u8 = @splat("•".*);

const Secret = struct {
    value: ui.TextBuffer = .{},

    fn view(s: *Secret, c: *ui.Context) void {
        _ = ui.textField(c, &s.value, .{ .password = true, .radius = 3, .width = .{ .px = 900 } });
    }
};

test "a password draws one bullet a character however long it is, in the radius asked for" {
    var s: Secret = .{};
    defer s.value.deinit();
    s.value.set(std.mem.asBytes(&letters));
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Secret.view), .{ .width = 920, .height = 100 });
    defer t.deinit();

    try testing.expect(t.hasText(std.mem.asBytes(&bullets)));
    try testing.expectEqual(3, t.ctx.nodes.items[1].style.radius);
}
