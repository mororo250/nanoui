//! What an arena reset every frame keeps for the next: all that recent frames
//! took, so that a frame like them, of any size, asks for no memory; but not
//! for good what one huge frame took.
const std = @import("std");
const Arena = std.heap.ArenaAllocator;

/// Never given back: keeping this much costs little.
pub const floor = 16 * 1024 * 1024;
/// Frames after which it is seen whether they used what is kept. A huge
/// frame's memory goes when none of a whole such run came near it.
pub const run = 120;

pub const FrameMemory = struct {
    /// The most a frame of this run used.
    most: usize = 0,
    frames: u32 = 0,

    /// Resets `arena`, which holds the last frame's.
    pub fn reset(m: *FrameMemory, arena: *Arena) void {
        const kept = arena.queryCapacity();
        m.most = @max(m.most, @min(used(arena), kept));
        m.frames += 1;
        var mode: Arena.ResetMode = .retain_capacity;
        if (m.frames >= run) {
            // Far above, and to well above: shrunk once, a run like this one
            // neither shrinks it again nor outgrows it.
            if (kept > @max(floor, m.most *| 4)) mode = .{ .retain_with_limit = @max(floor, m.most *| 2) };
            m.* = .{};
        }
        _ = arena.reset(mode);
    }

    fn used(arena: *const Arena) usize {
        var bytes: usize = 0;
        var at = arena.state.used_list;
        while (at) |node| : (at = node.next) bytes +|= node.end_index;
        return bytes;
    }
};
