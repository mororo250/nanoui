//! Memory that may have held a password is zeroed before it is let go.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// Zeroes so that the optimizer keeps it.
pub fn wipe(bytes: []u8) void {
    std.crypto.secureZero(u8, bytes);
}

/// `child`, zeroing what is freed or shrunk away. A block is never moved by
/// `child` itself (no remap), so no old copy stays behind a list's growth.
/// `child` must outlive the allocator.
pub fn allocator(child: *const Allocator) Allocator {
    return .{ .ptr = @constCast(child), .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
}

fn under(ctx: *anyopaque) *const Allocator {
    return @ptrCast(@alignCast(ctx));
}

fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
    return under(ctx).rawAlloc(len, alignment, ra);
}

fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ra: usize) bool {
    if (len < memory.len) wipe(memory[len..]);
    return under(ctx).rawResize(memory, alignment, len, ra);
}

fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
    return null;
}

fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
    wipe(memory);
    under(ctx).rawFree(memory, alignment, ra);
}
