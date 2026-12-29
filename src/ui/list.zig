//! A virtualized list, in the manner of GPUI's `uniform_list`: rows of one
//! height, of which only those in view (and a few around) are built, so a
//! list of a hundred thousand rows costs what a screenful does.
//!
//!     var rows = ui.list(c, .{ .count = items.len, .row_height = 28 });
//!     while (rows.next()) |i| {
//!         ui.row(c, .{ .height = .{ .px = 28 }, .align_items = .center });
//!         defer ui.end(c);
//!         ui.text(c, items[i].name, .{});
//!     }
//!     rows.end();
//!
//! The row with the keyboard is built also out of view, with its two
//! neighbours, so Return, Space, Tab and the host's focus work there as in
//! view. A row no longer in the list lets the keyboard go.
const std = @import("std");
const types = @import("types.zig");
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;

pub const Options = struct {
    count: usize,
    row_height: f32,
    width: types.Length = .fill,
    height: types.Length = .fill,
    gap: f32 = 0,
    padding: types.Edges = .{},
    /// Rows built beyond each edge of the view, for smooth scrolling.
    overscan: usize = 4,
    /// Scrolls the list to this offset (points) in this frame.
    scroll_to: ?f32 = null,
    /// What each row is, for a list whose rows come, go or move: rows are
    /// keyed by it, and the keyboard stays with its row. Without, a row is
    /// its place.
    row_key: ?RowKey = null,
};

/// `of(ctx, i)` is what row `i` is (a hash of its id).
pub const RowKey = struct {
    ctx: *const anyopaque,
    of: *const fn (*const anyopaque, usize) u64,

    /// `of(rows, i)` over `rows`, a const pointer to anything, without the
    /// app casting it back.
    pub fn from(rows: anytype, comptime of: fn (@TypeOf(rows), usize) u64) RowKey {
        const Typed = struct {
            fn call(ctx: *const anyopaque, i: usize) u64 {
                return of(@ptrCast(@alignCast(ctx)), i);
            }
        };
        return .{ .ctx = rows, .of = Typed.call };
    }
};

/// The row that had the keyboard when the list was last built.
pub const Held = struct {
    row: usize,
    key: u64,
    /// The box in the row that had it.
    box: u64,
};

/// The rows from `first` to before `last`.
const Range = struct { first: usize = 0, last: usize = 0 };

fn keyOf(opts: Options, i: usize) u64 {
    const k = opts.row_key orelse return i;
    return k.of(k.ctx, i);
}

fn find(opts: Options, held: Held) ?usize {
    if (held.row < opts.count and keyOf(opts, held.row) == held.key) return held.row;
    if (opts.row_key != null) for (0..opts.count) |i| if (keyOf(opts, i) == held.key) return i;
    return null;
}

/// The row with the keyboard, before the list is built (for a view's own
/// arrow keys, and `scroll_to`): call it where `list` is about to be called.
pub fn focused(c: *Context, opts: Options) ?usize {
    const held = c.list_focus.get(c.peekId(null)) orelse return null;
    return if (c.focus == held.box) find(opts, held) else null;
}

pub const Rows = struct {
    c: *Context,
    opts: Options,
    id: u64,
    /// The list's box, to describe or style.
    box: u32,
    /// The rows in view and those kept for the keyboard, the earlier first.
    ranges: [2]Range,
    range: usize = 0,
    /// The first row neither built nor stood for by a spacer.
    at: usize = 0,
    /// The row being built and its first box.
    row: ?struct { index: usize, from: usize } = null,
    /// The row found to have the keyboard, and the box in it that has it
    /// (0: none, so far).
    held: ?Held = null,
    focus_id: u64 = 0,

    /// The index of the next row to build, or null when there is none.
    pub fn next(r: *Rows) ?usize {
        r.look();
        while (r.range < r.ranges.len) : (r.range += 1) {
            const range = r.ranges[r.range];
            const i = @max(range.first, r.at);
            if (i >= range.last) continue;
            if (i > r.at) r.space(if (r.at == 0) "list-before" else "list-between", i - r.at);
            r.at = i + 1;
            r.row = .{ .index = i, .from = r.c.nodes.items.len };
            // Rows keep their identity (hover, animations) as the list scrolls.
            r.c.next_key_int = keyOf(r.opts, i);
            return i;
        }
        return null;
    }

    /// Whether the row just built has the keyboard.
    fn look(r: *Rows) void {
        const row = r.row orelse return;
        r.row = null;
        if (r.c.focus == 0) return;
        for (r.c.nodes.items[row.from..]) |n| if (n.id == r.c.focus) {
            r.held = .{ .row = row.index, .key = keyOf(r.opts, row.index), .box = n.id };
            r.focus_id = n.id;
            return;
        };
    }

    /// The room of `count` rows that are not built.
    fn space(r: *Rows, name: []const u8, count: usize) void {
        const pitch = r.opts.row_height + r.opts.gap;
        _ = r.c.leaf(.{ .height = .{ .px = pitch * @as(f32, @floatFromInt(count)) - r.opts.gap } }, .none, name);
    }

    /// Closes the list: the room of the rows after the last built, then the box.
    pub fn end(r: *Rows) void {
        r.look();
        if (r.opts.count > r.at) r.space("list-after", r.opts.count - r.at);
        r.c.end();
        if (r.held) |held| {
            r.c.list_focus.put(r.c.gpa, r.id, held) catch {};
        } else _ = r.c.list_focus.remove(r.id);
    }
};

pub fn list(c: *Context, opts: Options) Rows {
    c.retain.virtual_list = true;
    const id = c.peekId(null);
    if (opts.scroll_to) |y| c.scroll.put(c.gpa, id, @max(0, y)) catch {};
    const i = c.open(.{
        .direction = .column,
        .width = opts.width,
        .height = opts.height,
        .padding = opts.padding,
        .scroll = true,
    }, null);
    std.debug.assert(c.node(i).id == id);
    const pitch = opts.row_height + opts.gap;
    // The view's height as the last frame laid it out; a screenful at first.
    const view_h = if (c.rects.get(id)) |r| r.h else c.size.h;
    // The list knows its height: keep the offset inside it before building
    // the spacers that make it, which layout would otherwise clamp too late.
    const content_h = pitch * @as(f32, @floatFromInt(opts.count)) - opts.gap + opts.padding.vertical();
    const max_scroll = @max(0, content_h - view_h);
    if (c.scroll.getPtr(id)) |sc| sc.* = std.math.clamp(sc.*, 0, max_scroll);
    const offset = @max(0, (c.scroll.get(id) orelse 0) - opts.padding.top);
    const first_visible: usize = @intFromFloat(@floor(offset / pitch));
    const visible: usize = @intFromFloat(@ceil(view_h / pitch) + 1);
    const first = first_visible -| opts.overscan;
    const last = @min(opts.count, first_visible + visible + opts.overscan);
    // The spacers stand for rows and their gaps: the gap between them and
    // the first row built is the column's own.
    c.node(i).style.gap = opts.gap;
    var near: Range = .{ .first = @min(first, last), .last = last };
    var kept: Range = .{};
    if (c.list_focus.get(id)) |held| {
        if (find(opts, held)) |row| {
            kept = .{ .first = row -| 1, .last = @min(opts.count, row + 2) };
        } else if (c.focus == held.box) {
            c.focus = 0;
            c.changed = true;
        }
    }
    if (kept.first < near.first) std.mem.swap(Range, &near, &kept);
    return .{ .c = c, .opts = opts, .id = id, .box = i, .ranges = .{ near, kept } };
}
