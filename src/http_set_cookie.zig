//! Apple's systems join the `Set-Cookie` headers of an answer into one value
//! with ", ". This takes it apart again.
const std = @import("std");
const mem = std.mem;

/// The cookies of one joined value, in order. A ", " starts the next one only
/// where a cookie's name and "=" follow, so the comma of a date in `Expires`
/// stays.
pub const Iterator = struct {
    rest: []const u8,

    pub fn next(it: *Iterator) ?[]const u8 {
        if (it.rest.len == 0) return null;
        var from: usize = 0;
        while (mem.findPos(u8, it.rest, from, ", ")) |at| {
            from = at + 2;
            if (!startsCookie(it.rest[from..])) continue;
            defer it.rest = it.rest[from..];
            return it.rest[0..at];
        }
        defer it.rest = "";
        return it.rest;
    }
};

/// Whether `text` begins with a name (RFC 9110's token) and "=".
fn startsCookie(text: []const u8) bool {
    for (text, 0..) |byte, i| switch (byte) {
        '=' => return i > 0,
        'a'...'z', 'A'...'Z', '0'...'9', '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~' => {},
        else => return false,
    };
    return false;
}

test "a joined Set-Cookie is split before each name, not at other commas" {
    const dated = "__Host-s=1; Expires=Tue, 29 Dec 2026 07:00:00 GMT; Path=/";
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "a=1; Path=/", &.{"a=1; Path=/"} },
        .{ "a=1, b=2; Secure", &.{ "a=1", "b=2; Secure" } },
        .{ dated, &.{dated} },
        .{ dated ++ ", b=2; Expires=Wed, 30 Dec 2026 07:00:00 GMT", &.{ dated, "b=2; Expires=Wed, 30 Dec 2026 07:00:00 GMT" } },
        .{ "a=\"x, y z\", =odd, b=", &.{ "a=\"x, y z\", =odd", "b=" } },
        .{ "", &.{} },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var it: Iterator = .{ .rest = case[0] };
        for (case[1]) |want| try std.testing.expectEqualStrings(want, it.next().?);
        try std.testing.expectEqual(null, it.next());
    }
}
