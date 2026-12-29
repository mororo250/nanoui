//! A text field's undo history (Vim's u and ^R, Emacs's C-_ and C-/),
//! with no limit on its steps or on the text's size. Each step keeps only
//! the bytes it took out and put in, so the history grows with what was
//! changed; one copy of the current text finds each change. A run of
//! typing is one step, as both editors have it (in Vim, one insert
//! session, with the command that began it); text the app sets between
//! events is a step of its own, so undo never loses it silently. What it
//! frees is zeroed: a field shown as a password may have shown its text
//! before (a password field itself records nothing).
const std = @import("std");
const secret = @import("secret.zig");

/// At byte `at`, `removed` gave way to `inserted`.
const Step = struct {
    at: usize,
    removed: std.ArrayList(u8) = .empty,
    inserted: std.ArrayList(u8) = .empty,
    /// The caret on either side.
    before: usize,
    after: usize,

    fn deinit(s: *Step, gpa: std.mem.Allocator) void {
        s.removed.deinit(gpa);
        s.inserted.deinit(gpa);
    }

    /// Takes in a further change to the text `now`, which this step left.
    fn join(s: *Step, gpa: std.mem.Allocator, now: []const u8, at: usize, gone: usize, came: []const u8) !void {
        if (at < s.at) {
            try s.removed.insertSlice(gpa, 0, now[at..s.at]);
            try s.inserted.insertSlice(gpa, 0, now[at..s.at]);
            s.at = at;
        }
        const end = s.at + s.inserted.items.len;
        if (at + gone > end) {
            try s.removed.appendSlice(gpa, now[end .. at + gone]);
            try s.inserted.appendSlice(gpa, now[end .. at + gone]);
        }
        try replace(&s.inserted, gpa, at - s.at, gone, came);
    }
};

fn replace(list: *std.ArrayList(u8), gpa: std.mem.Allocator, at: usize, len: usize, bytes: []const u8) !void {
    const before = list.items.len;
    try list.replaceRange(gpa, at, len, bytes);
    if (list.items.len < before) secret.wipe(list.items.ptr[list.items.len..before]);
}

/// What an undo or redo does to the text: the `len` bytes at `from` become
/// `bytes`, which stay valid until the history changes.
pub const Change = struct { from: usize, len: usize, bytes: []const u8, caret: usize };

pub const History = struct {
    steps: std.ArrayList(Step) = .empty,
    /// How many of `steps` the text has had; the rest can be redone.
    at: usize = 0,
    /// The text and caret after those steps, once `started`.
    now: std.ArrayList(u8) = .empty,
    caret: usize = 0,
    started: bool = false,
    /// The last change was typing: more typing joins it.
    group: bool = false,
    /// Undo or redo ran in this event: nothing to record after it.
    restored: bool = false,

    pub fn deinit(h: *History, child: *const std.mem.Allocator) void {
        h.drop(secret.allocator(child));
    }

    fn drop(h: *History, gpa: std.mem.Allocator) void {
        h.truncate(gpa, 0);
        h.steps.deinit(gpa);
        h.now.deinit(gpa);
        h.* = .{};
    }

    fn truncate(h: *History, gpa: std.mem.Allocator, keep: usize) void {
        for (h.steps.items[keep..]) |*s| s.deinit(gpa);
        h.steps.shrinkRetainingCapacity(keep);
    }

    pub fn canUndo(h: *const History) bool {
        return h.at > 0;
    }

    pub fn canRedo(h: *const History) bool {
        return h.at < h.steps.items.len;
    }

    /// Records how `text` differs from `now`, as a new step or as part of
    /// the last one. A gap in recorded edits invalidates the history, so
    /// running out of memory drops it.
    fn record(h: *History, gpa: std.mem.Allocator, text: []const u8, caret: usize, joins: bool) void {
        h.tryRecord(gpa, text, caret, joins) catch h.drop(gpa);
    }

    fn tryRecord(h: *History, gpa: std.mem.Allocator, text: []const u8, caret: usize, joins: bool) !void {
        const old = h.now.items;
        const at = std.mem.indexOfDiff(u8, old, text) orelse return;
        const most = @min(old.len, text.len) - at;
        var tail: usize = 0;
        while (tail < most and old[old.len - 1 - tail] == text[text.len - 1 - tail]) tail += 1;
        const gone = old.len - at - tail;
        const came = text[at .. text.len - tail];
        // With steps to redo (Vim's `u`, then `i`), more typing is a step of
        // its own: they redo onto the text as it was.
        if (joins and h.at == h.steps.items.len) {
            const last = &h.steps.items[h.at - 1];
            try last.join(gpa, old, at, gone, came);
            last.after = caret;
        } else {
            h.truncate(gpa, h.at);
            try h.steps.ensureUnusedCapacity(gpa, 1);
            var step: Step = .{ .at = at, .before = h.caret, .after = caret };
            errdefer step.deinit(gpa);
            // Exactly: a list's first growth would dwarf a typed byte.
            try step.removed.ensureTotalCapacityPrecise(gpa, gone);
            step.removed.appendSliceAssumeCapacity(old[at..][0..gone]);
            try step.inserted.ensureTotalCapacityPrecise(gpa, came.len);
            step.inserted.appendSliceAssumeCapacity(came);
            h.steps.appendAssumeCapacity(step);
            h.at += 1;
        }
        try replace(&h.now, gpa, at, gone, came);
        h.caret = caret;
    }

    /// Before an event: the text as it is now is a state (the first, or one
    /// the app set since).
    pub fn begin(h: *History, child: *const std.mem.Allocator, text: []const u8, caret: usize) void {
        const gpa = secret.allocator(child);
        h.restored = false;
        if (!h.started) {
            h.now.appendSlice(gpa, text) catch return;
            h.caret = caret;
            h.started = true;
        } else if (!std.mem.eql(u8, h.now.items, text)) {
            h.group = false;
            h.record(gpa, text, caret, false);
        }
    }

    /// After an event: records the change, joining a run of typing.
    pub fn commit(h: *History, child: *const std.mem.Allocator, text: []const u8, caret: usize, changed: bool, typing: bool) void {
        const gpa = secret.allocator(child);
        if (h.restored) return;
        if (!changed) {
            if (h.started and caret != h.caret) h.group = false;
            return;
        }
        if (!h.started or std.mem.eql(u8, h.now.items, text)) return;
        h.record(gpa, text, caret, typing and h.group and h.at > 0);
        h.group = h.started and typing;
    }

    /// The next typing joins the change just made (Vim's c, s, o: one step).
    pub fn join(h: *History) void {
        h.group = true;
    }

    /// Takes back the last step, or null at the oldest. `text` is the field's:
    /// a change this event has not recorded yet is the step taken back.
    pub fn undo(h: *History, child: *const std.mem.Allocator, text: []const u8, caret: usize) ?Change {
        const gpa = secret.allocator(child);
        if (h.started and !std.mem.eql(u8, h.now.items, text)) h.record(gpa, text, caret, false);
        if (!h.canUndo()) return null;
        const s = &h.steps.items[h.at - 1];
        h.at -= 1;
        return h.move(gpa, s.at, s.inserted.items.len, s.removed.items, s.before);
    }

    pub fn redo(h: *History, child: *const std.mem.Allocator, text: []const u8) ?Change {
        const gpa = secret.allocator(child);
        if (!h.canRedo() or !std.mem.eql(u8, h.now.items, text)) return null;
        const s = &h.steps.items[h.at];
        h.at += 1;
        return h.move(gpa, s.at, s.removed.items.len, s.inserted.items, s.after);
    }

    fn move(h: *History, gpa: std.mem.Allocator, from: usize, len: usize, bytes: []const u8, caret: usize) ?Change {
        replace(&h.now, gpa, from, len, bytes) catch {
            h.drop(gpa);
            return null;
        };
        h.caret = caret;
        h.group = false;
        h.restored = true;
        return .{ .from = from, .len = len, .bytes = bytes, .caret = caret };
    }
};

/// One event that leaves the text as `text`.
fn edit(h: *History, gpa: std.mem.Allocator, text: []const u8, typing: bool) void {
    h.begin(&gpa, h.now.items, h.caret);
    h.commit(&gpa, text, text.len, true, typing);
}

fn back(h: *History, gpa: std.mem.Allocator) ?[]const u8 {
    _ = h.undo(&gpa, h.now.items, h.caret) orelse return null;
    return h.now.items;
}

fn forth(h: *History, gpa: std.mem.Allocator) ?[]const u8 {
    _ = h.redo(&gpa, h.now.items) orelse return null;
    return h.now.items;
}

fn kept(h: *const History) usize {
    var n: usize = 0;
    for (h.steps.items) |s| n += s.removed.capacity + s.inserted.capacity;
    return n;
}

test "typing is one step; undo and redo walk the states; a new change drops redo" {
    const gpa = std.testing.allocator;
    var h: History = .{};
    defer h.deinit(&gpa);
    h.begin(&gpa, "", 0);
    edit(&h, gpa, "a", true);
    edit(&h, gpa, "ab", true);
    edit(&h, gpa, "", false); // a kill
    try std.testing.expectEqualStrings("ab", back(&h, gpa).?);
    try std.testing.expectEqualStrings("", back(&h, gpa).?);
    try std.testing.expect(back(&h, gpa) == null);
    try std.testing.expectEqualStrings("ab", forth(&h, gpa).?);
    edit(&h, gpa, "abc", true);
    try std.testing.expect(!h.canRedo());
    // Text the app set is a state of its own.
    h.begin(&gpa, "ls -la", 6);
    try std.testing.expectEqualStrings("abc", back(&h, gpa).?);
}

test "a change not yet recorded is what undo takes back" {
    const gpa = std.testing.allocator;
    var h: History = .{};
    defer h.deinit(&gpa);
    h.begin(&gpa, "abc", 3);
    const change = h.undo(&gpa, "ab", 2).?;
    try std.testing.expectEqualStrings("c", change.bytes);
    try std.testing.expectEqual(2, change.from);
    try std.testing.expectEqual(3, change.caret);
}

test "every step of any mix of changes can be undone and redone" {
    const gpa = std.testing.allocator;
    var h: History = .{};
    defer h.deinit(&gpa);
    var prng: std.Random.DefaultPrng = .init(1);
    const r = prng.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var states: std.ArrayList([]u8) = .empty;
    defer {
        for (states.items) |s| gpa.free(s);
        states.deinit(gpa);
    }
    try states.append(gpa, try gpa.dupe(u8, ""));
    h.begin(&gpa, "", 0);
    for (0..2000) |_| {
        const from = r.uintAtMost(usize, text.items.len);
        const gone = r.uintAtMost(usize, @min(text.items.len - from, 3));
        var came: [3]u8 = undefined;
        for (&came) |*ch| ch.* = 'a' + r.uintLessThan(u8, 3);
        try text.replaceRange(gpa, from, gone, came[0..r.uintAtMost(usize, 3)]);
        const at = h.at;
        edit(&h, gpa, text.items, r.boolean());
        const copy = try gpa.dupe(u8, text.items);
        errdefer gpa.free(copy);
        if (h.at > at) {
            try states.append(gpa, copy);
        } else {
            gpa.free(states.items[at]);
            states.items[at] = copy;
        }
    }
    try std.testing.expect(h.at > 500);
    var i = h.at;
    // A run that typed and took it back again is a step that changes nothing.
    while (i > 0) : (i -= 1) try std.testing.expectEqualStrings(states.items[i - 1], back(&h, gpa).?);
    try std.testing.expect(back(&h, gpa) == null);
    for (states.items[1..]) |s| try std.testing.expectEqualStrings(s, forth(&h, gpa).?);
    try std.testing.expect(forth(&h, gpa) == null);
}

test "a 200 KiB text keeps every step, in memory that grows with the changes" {
    const gpa = std.testing.allocator;
    var h: History = .{};
    defer h.deinit(&gpa);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    try text.appendNTimes(gpa, 'x', 200 * 1024);
    h.begin(&gpa, text.items, 0);
    // A thousand separate changes in the middle, then one long run.
    for (0..1000) |i| {
        try text.insert(gpa, 100_000 + i, 'y');
        edit(&h, gpa, text.items, false);
    }
    for (0..1000) |_| {
        try text.append(gpa, 'z');
        edit(&h, gpa, text.items, true);
    }
    try std.testing.expectEqual(1001, h.at);
    try std.testing.expect(kept(&h) < 64 * 1024);
    for (0..1001) |_| try std.testing.expect(back(&h, gpa) != null);
    try std.testing.expectEqual(200 * 1024, h.now.items.len);
    try std.testing.expect(std.mem.allEqual(u8, h.now.items, 'x'));
}
