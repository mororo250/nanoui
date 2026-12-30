//! A request's options against servers on loopback ports, and the wiping of a
//! body, through the backend of Linux, Windows and Android.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const http = @import("http.zig");
const portable = @import("http_portable.zig");

const apple = builtin.os.tag == .macos or builtin.os.tag == .ios;
const bundled = @import("build_options").bundled_http;

/// Answers every request with `status`, a `Location` and two cookies, and
/// keeps what it was sent. `stop` ends it.
const Server = struct {
    server: Io.net.Server,
    io: Io,
    status: u16 = 200,
    location: []const u8 = "",
    requests: usize = 0,
    /// The last request, head and body.
    last: [1024]u8 = undefined,
    len: usize = 0,

    fn port(s: *const Server) u16 {
        return s.server.socket.address.getPort();
    }

    fn run(s: *Server) void {
        while (true) {
            var stream = s.server.accept(s.io) catch return;
            defer stream.close(s.io);
            var in_buf: [8192]u8 = undefined;
            var reader = stream.reader(s.io, &in_buf);
            var head: [1024]u8 = undefined;
            var at: usize = 0;
            while (std.mem.indexOf(u8, head[0..at], "\r\n\r\n") == null and at < head.len) : (at += 1) {
                head[at] = reader.interface.takeByte() catch break;
            }
            if (std.mem.startsWith(u8, head[0..at], "QUIT ")) return;
            // The body, as long as the head says.
            var lines = std.mem.tokenizeSequence(u8, head[0..at], "\r\n");
            var length: usize = 0;
            while (lines.next()) |line| {
                if (std.ascii.startsWithIgnoreCase(line, "content-length: ")) length = std.fmt.parseInt(usize, line[16..], 10) catch 0;
            }
            s.requests += 1;
            @memcpy(s.last[0..at], head[0..at]);
            for (0..length) |_| {
                const byte = reader.interface.takeByte() catch break;
                if (at == s.last.len) continue;
                s.last[at] = byte;
                at += 1;
            }
            s.len = at;
            var out_buf: [512]u8 = undefined;
            var writer = stream.writer(s.io, &out_buf);
            const w = &writer.interface;
            w.print("HTTP/1.1 {d} X\r\nLocation: {s}\r\nSet-Cookie: a=1\r\nSet-Cookie: b=2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{ s.status, s.location }) catch return;
            w.flush() catch return;
        }
    }

    fn stop(s: *const Server) void {
        const address = Io.net.IpAddress.parse("127.0.0.1", s.port()) catch return;
        var stream = address.connect(s.io, .{ .mode = .stream }) catch return;
        defer stream.close(s.io);
        var buf: [64]u8 = undefined;
        var writer = stream.writer(s.io, &buf);
        writer.interface.writeAll("QUIT \r\n\r\n") catch return;
        writer.interface.flush() catch return;
    }
};

test "with manual_redirect the 3xx is the answer and nothing goes on" {
    if (apple or !bundled) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var threaded: Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const any = try Io.net.IpAddress.parse("127.0.0.1", 0);
    for ([_]u16{ 301, 302, 303, 307, 308 }) |status| {
        for ([_]bool{ false, true }) |elsewhere| {
            errdefer std.log.err("{d} elsewhere: {}", .{ status, elsewhere });
            var other: Server = .{ .server = try any.listen(io, .{ .reuse_address = true }), .io = io };
            defer other.server.deinit(io);
            var own: Server = .{ .server = try any.listen(io, .{ .reuse_address = true }), .io = io, .status = status };
            defer own.server.deinit(io);
            var location_buf: [64]u8 = undefined;
            own.location = if (elsewhere) try std.fmt.bufPrint(&location_buf, "http://127.0.0.1:{d}/there", .{other.port()}) else "/there";
            var url_buf: [64]u8 = undefined;
            const url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/login", .{own.port()});
            const own_thread = try std.Thread.spawn(.{}, Server.run, .{&own});
            const other_thread = try std.Thread.spawn(.{}, Server.run, .{&other});
            var answer = http.send(gpa, .{
                .url = url,
                .method = "POST",
                .body = "secret-body",
                .headers = &.{.{ .name = "Cookie", .value = "c=3" }},
                .manual_redirect = true,
                .caller_cookies = true,
                .timeout = 5,
            });
            defer answer.deinit();
            own.stop();
            other.stop();
            own_thread.join();
            other_thread.join();

            try std.testing.expectEqual(status, answer.status());
            try std.testing.expectEqualStrings(own.location, answer.header("location").?);
            try std.testing.expectEqualStrings(url, answer.url());
            var cookies: usize = 0;
            for (answer.headers()) |h| {
                if (std.mem.eql(u8, h.name, "set-cookie")) cookies += 1;
            }
            try std.testing.expectEqual(2, cookies);
            // The one request, which had both; no second one anywhere.
            try std.testing.expectEqual(1, own.requests);
            try std.testing.expectEqual(0, other.requests);
            try std.testing.expect(std.mem.indexOf(u8, own.last[0..own.len], "cookie: c=3") != null);
            try std.testing.expect(std.mem.endsWith(u8, own.last[0..own.len], "secret-body"));
        }
    }
}

/// An app's sender: redirects "/from" elsewhere, waits on "/late", answers
/// the rest.
const Custom = struct {
    var hops: usize = 0;
    var cookies_elsewhere: bool = false;

    fn send(gpa: std.mem.Allocator, io: Io, req: http.Request, answer: *http.Answer) anyerror!void {
        hops += 1;
        if (std.mem.endsWith(u8, req.url, "/late")) try io.sleep(.fromSeconds(30), .awake);
        if (std.mem.endsWith(u8, req.url, "/from")) {
            answer.status = 302;
            return answer.addHeader(gpa, "Location", "http://elsewhere.invalid/to");
        }
        for (req.headers) |h| cookies_elsewhere = cookies_elsewhere or std.mem.eql(u8, h.name, "cookie");
        answer.status = 200;
        answer.body = try gpa.dupe(u8, "custom");
    }
};

test "an app's sender sends each hop, under NanoUI's redirects and timeout" {
    if (apple) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    http.sender = Custom.send;
    defer http.sender = null;

    var followed = http.send(gpa, .{ .url = "http://here.invalid/from", .headers = &.{.{ .name = "Cookie", .value = "c=3" }} });
    defer followed.deinit();
    try std.testing.expectEqualStrings("custom", followed.body());
    try std.testing.expectEqualStrings("http://elsewhere.invalid/to", followed.url());
    try std.testing.expectEqual(2, Custom.hops);
    try std.testing.expect(!Custom.cookies_elsewhere);

    var late = http.send(gpa, .{ .url = "http://here.invalid/late", .timeout = 1 });
    defer late.deinit();
    try std.testing.expectEqual(0, late.status());
    try std.testing.expectEqualStrings("timed out", late.err());
}

/// Looks at the block a request's body was copied to as it is freed.
const BodyWatch = struct {
    const len = 4099; // Nothing else asks for this many bytes.
    block: std.atomic.Value(usize) = .init(0),
    zeroed: std.atomic.Value(u32) = .init(0),
    dirty: std.atomic.Value(u32) = .init(0),
    /// Allocations still to grant after the body's.
    left: usize = std.math.maxInt(usize),

    fn allocator(w: *BodyWatch) std.mem.Allocator {
        return .{ .ptr = w, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, n: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const w: *BodyWatch = @ptrCast(@alignCast(ctx));
        if (w.block.load(.acquire) != 0 and w.left != std.math.maxInt(usize)) {
            if (w.left == 0) return null;
            w.left -= 1;
        }
        const got = std.testing.allocator.rawAlloc(n, alignment, ra) orelse return null;
        if (n == len) w.block.store(@intFromPtr(got), .release);
        return got;
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, n: usize, ra: usize) bool {
        return std.testing.allocator.rawResize(memory, alignment, n, ra);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        return std.testing.allocator.rawRemap(memory, alignment, n, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const w: *BodyWatch = @ptrCast(@alignCast(ctx));
        if (@intFromPtr(memory.ptr) == w.block.load(.acquire) and memory.len == len) {
            w.block.store(0, .release);
            _ = (if (std.mem.allEqual(u8, memory, 0)) &w.zeroed else &w.dirty).fetchAdd(1, .acq_rel);
        }
        std.testing.allocator.rawFree(memory, alignment, ra);
    }

    fn expectZeroed(w: *const BodyWatch) !void {
        try std.testing.expectEqual(1, w.zeroed.load(.acquire));
        try std.testing.expectEqual(0, w.dirty.load(.acquire));
    }
};

/// Sends a secret body to `port` and returns what came of it.
fn sendSecret(w: *BodyWatch, port: u16, expected: u16) !void {
    const gpa = w.allocator();
    var url_buf: [64]u8 = undefined;
    const url = try std.fmt.bufPrint(&url_buf, "http://127.0.0.1:{d}/end", .{port});
    var body: [BodyWatch.len]u8 = @splat('s');
    var answer: http.Answer = .{};
    defer {
        gpa.free(answer.body);
        answer.freeHead(gpa);
        if (answer.err_owned) gpa.free(answer.err);
    }
    portable.sendSync(gpa, .{ .url = url, .method = "POST", .body = &body, .headers = &.{.{ .name = "X-A", .value = "b" }}, .timeout = 1 }, &answer);
    try std.testing.expectEqual(expected, answer.status);
}

test "the copy of a request's body is zeroed before it is freed" {
    if (!bundled) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var threaded: Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const any = try Io.net.IpAddress.parse("127.0.0.1", 0);

    // Answered.
    var ts: Server = .{ .server = try any.listen(io, .{ .reuse_address = true }), .io = io };
    const thread = try std.Thread.spawn(.{}, Server.run, .{&ts});
    var answered: BodyWatch = .{};
    const got = sendSecret(&answered, ts.port(), 200);
    ts.stop();
    thread.join();
    ts.server.deinit(io);
    try got;
    try answered.expectZeroed();

    // Given up on: a server that takes the connection and says nothing.
    var silent = try any.listen(io, .{ .reuse_address = true });
    const port = silent.socket.address.getPort();
    var late: BodyWatch = .{};
    try sendSecret(&late, port, 0);
    try late.expectZeroed();

    // Refused.
    silent.deinit(io);
    var refused: BodyWatch = .{};
    try sendSecret(&refused, port, 0);
    try refused.expectZeroed();

    // Never started: memory ran out after the copy was made.
    var short: BodyWatch = .{ .left = 2 };
    try sendSecret(&short, port, 0);
    try short.expectZeroed();
}
