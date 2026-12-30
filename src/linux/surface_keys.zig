//! Keyboard and input-method handling for a Linux surface (extracted from
//! `surface.zig` to keep both files small and focused).
const std = @import("std");
const normalizePaste = @import("../ui/clipboard.zig").normalizePaste;
const ime = @import("ime.zig");
const gtk = @import("gtk.zig");
const ui = @import("../ui/ui.zig");
const ctx_mod = @import("../ui/context.zig");
const Surface = @import("surface.zig").Surface;

fn of(data: ?*anyopaque) *Surface {
    return @ptrCast(@alignCast(data));
}

/// GDK key values of the keys that are not text.
fn keyOf(keyval: c_uint) ?ctx_mod.Key {
    return switch (keyval) {
        0xff08 => .backspace,
        0xffff, 0xff9f => .delete,
        0xff63, 0xff9e => .insert,
        0xff51 => .left,
        0xff52 => .up,
        0xff53 => .right,
        0xff54 => .down,
        0xff50 => .home,
        0xff57 => .end,
        0xff0d, 0xff8d => .enter,
        0xff09, 0xfe20 => .tab,
        0xff1b => .escape,
        0xff55 => .page_up,
        0xff56 => .page_down,
        0xffbe...0xffc9 => @fromBackingInt(@intCast(@backingInt(ctx_mod.Key.f1) + (keyval - 0xffbe))),
        else => null,
    };
}

pub fn onKey(_: *gtk.Widget, e: *gtk.Event, data: ?*anyopaque) callconv(.c) c_int {
    var keyval: c_uint = 0;
    var state: c_uint = 0;
    _ = gtk.v3.gdk_event_get_keyval(e, &keyval);
    _ = gtk.v3.gdk_event_get_state(e, &state);
    const s = of(data);
    return @intFromBool(keyPress(s, keyval, state, e));
}

pub fn onKeyRelease(_: *gtk.Widget, e: *gtk.Event, data: ?*anyopaque) callconv(.c) c_int {
    const s = of(data);
    var keyval: c_uint = 0;
    var state: c_uint = 0;
    _ = gtk.v3.gdk_event_get_keyval(e, &keyval);
    _ = gtk.v3.gdk_event_get_state(e, &state);
    keyRelease(s, keyval, state);
    return if (s.ctx.focused_text != null) gtk.v3.gtk_im_context_filter_keypress(s.im, e) else 0;
}

/// With no text field focused a printable key is offered to the view before
/// the input method types it, which GTK 4's would without a `key-pressed`: a
/// view's own keys need the press, as on macOS. True if the view took it.
pub fn offerPrintable(s: *Surface, keyval: c_uint, state: c_uint) bool {
    if (keyOf(keyval) != null or state & (gtk.control_mask | gtk.alt_mask) != 0 or s.ctx.focused_text != null) return false;
    const key = shortcutKey(keyval);
    if (key < ' ' or key == ui.Shortcut.backspace) return false;
    const in = &s.ctx.input;
    in.shift = state & gtk.shift_mask != 0;
    in.cmd = false;
    in.ctrl = false;
    in.alt = false;
    return offer(s, .{ .key = key, .shift = in.shift });
}

/// A frame offering `sc`; true if the view took it.
fn offer(s: *Surface, sc: ui.Shortcut) bool {
    const in = &s.ctx.input;
    // Held: GTK says nothing of auto-repeat, but no release came between.
    in.repeat = s.held_key == sc.key;
    s.held_key = sc.key;
    s.ctx.shortcut_taken = false;
    in.shortcut = sc;
    s.frame();
    in.shortcut = null;
    in.repeat = false;
    return s.ctx.shortcut_taken;
}

/// A key let go: a frame with `input.key_up`, named as a press offers it.
pub fn keyRelease(s: *Surface, keyval: c_uint, state: c_uint) void {
    const key = shortcutKey(keyval);
    if (key == s.held_key) s.held_key = 0;
    // Modifiers alone have no character.
    if (key == 0) return;
    const in = &s.ctx.input;
    in.shift = state & gtk.shift_mask != 0;
    in.cmd = false;
    in.ctrl = state & gtk.control_mask != 0;
    in.alt = state & gtk.alt_mask != 0;
    in.queueKeyUp(s.gpa, .{ .key = key, .ctrl = in.ctrl, .alt = in.alt, .shift = in.shift });
    s.frame();
}

/// The keyboard goes elsewhere, and with it the releases of the keys held.
pub fn releaseKeys(s: *Surface) void {
    s.held_key = 0;
    s.ctx.input.releaseKeys();
}

fn shortcutKey(keyval: c_uint) u21 {
    const S = ui.Shortcut;
    if (keyval >= 0xffbe and keyval <= 0xffc9) return S.f(@intCast(keyval - 0xffbe + 1));
    if (keyOf(keyval)) |k| return switch (k) {
        .backspace => S.backspace,
        .delete => S.forward_delete,
        .insert => S.insert,
        .left => S.left,
        .right => S.right,
        .up => S.up,
        .down => S.down,
        .home => S.home,
        .end => S.end,
        .enter => S.enter,
        .tab => S.tab,
        .escape => S.escape,
        .page_up => S.page_up,
        .page_down => S.page_down,
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => 0,
    };
    const cp: u21 = @intCast(gtk.api.gdk_keyval_to_unicode(keyval));
    return if (cp < 128) std.ascii.toLower(@intCast(cp)) else cp;
}

/// In GTK 3 a focused text field offers the key to the IM before shortcuts.
/// Other views get shortcuts and named keys first. In GTK 4 the controller
/// already filtered the key and passes no native event.
pub fn keyPress(s: *Surface, keyval: c_uint, state: c_uint, e: ?*gtk.Event) bool {
    const g = &gtk.api;
    const in = &s.ctx.input;
    in.shift = state & gtk.shift_mask != 0;
    in.cmd = false;
    const ctrl = state & gtk.control_mask != 0;
    const alt = state & gtk.alt_mask != 0;
    in.ctrl = ctrl;
    in.alt = alt;
    const editing = s.ctx.focused_text != null;
    const key = keyOf(keyval);
    if (ime.keyBefore(s, if (editing) e else null, key == .escape)) return true;
    // Key combinations go to the menus' accelerators, then the view.
    const special: ?u21 = if (key) |k| switch (k) {
        .up => ui.Shortcut.up,
        .down => ui.Shortcut.down,
        .left => ui.Shortcut.left,
        .right => ui.Shortcut.right,
        .tab => ui.Shortcut.tab,
        .escape => ui.Shortcut.escape,
        .enter => ui.Shortcut.enter,
        .page_up => ui.Shortcut.page_up,
        .page_down => ui.Shortcut.page_down,
        .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10, .f11, .f12 => shortcutKey(keyval),
        else => null,
    } else null;
    const cp: u21 = @intCast(g.gdk_keyval_to_unicode(keyval));
    const base: u21 = special orelse if (cp < 128) std.ascii.toLower(@intCast(cp)) else cp;
    // A function key types nothing, so a field never keeps it from the view.
    const function = keyval >= 0xffbe and keyval <= 0xffc9;
    const bound = base != 0 and (ctrl or alt or function or (special != null and (base == ui.Shortcut.up or base == ui.Shortcut.down or base == ui.Shortcut.page_up or base == ui.Shortcut.page_down or base == ui.Shortcut.tab or base == ui.Shortcut.escape)));
    // With no text field focused every key is offered, as on macOS. GTK 4's
    // printable keys were already, on the way down (`offerPrintable`).
    const name = shortcutKey(keyval);
    const free = !editing and name != 0 and !(gtk.v4 and key == null);
    if (bound or free) {
        const sc: ui.Shortcut = .{ .key = if (editing) base else name, .ctrl = ctrl, .alt = alt, .shift = in.shift };
        if (bound and s.window.app.accelerator(sc)) return true;
        if (ctrl and s.ctx.focused_text != null and editShortcut(s, base)) return true;
        // Let the view claim a rich paste even when there is a text
        // representation too. Never redirect it to a newly focused field.
        const target = if (s.ctx.focused_text) |f| f.id else null;
        if (offer(s, sc)) return true;
        if (ctrl and !alt and base == 'v') return paste(s, target orelse return false);
    }
    if (key) |k| {
        in.key = k;
        s.frame();
        return true;
    }
    if (ctrl or e == null) return false;
    return ime.keyAfter(s, if (editing) null else e, cp);
}

fn paste(s: *Surface, target: u64) bool {
    if (s.paste_waiter != null or s.in_frame or s.ctx.focus != target) return true;
    var live = true;
    s.paste_waiter = &live;
    defer if (live) {
        s.paste_waiter = null;
    };
    const gpa = s.gpa;
    const pasted = @import("desktop.zig").clipboard.readText(gpa) catch return true;
    const text = pasted orelse return !live;
    defer gpa.free(text);
    if (!live or s.ctx.focus != target or s.ctx.focused_text == null or text.len == 0) return true;
    s.ctx.paste_op = true;
    return sendEdit(s, .{ .insert = normalizePaste(text, s.ctx.focused_multiline) });
}

/// Ctrl+C, X and A in a text field: copy, cut, select all.
fn editShortcut(s: *Surface, key: u21) bool {
    const op: ctx_mod.TextOp = switch (key) {
        'c' => .{ .command = .copy },
        'x' => .{ .command = .cut },
        'a' => .{ .command = .select_all },
        else => return false,
    };
    return sendEdit(s, op);
}

fn sendEdit(s: *Surface, op: ctx_mod.TextOp) bool {
    var ops = [1]ctx_mod.TextOp{op};
    s.ctx.input.ops = &ops;
    s.frame();
    s.ctx.input.ops = &.{};
    return true;
}

test "Linux keyOf maps Insert and keypad Insert/Delete keysyms" {
    try std.testing.expectEqual(@as(?ctx_mod.Key, .insert), keyOf(0xff63));
    try std.testing.expectEqual(@as(?ctx_mod.Key, .insert), keyOf(0xff9e));
    try std.testing.expectEqual(@as(?ctx_mod.Key, .delete), keyOf(0xffff));
    try std.testing.expectEqual(@as(?ctx_mod.Key, .delete), keyOf(0xff9f));
    try std.testing.expectEqual(@as(?ctx_mod.Key, null), keyOf(0xffb6));
    try std.testing.expectEqual(@as(?ctx_mod.Key, null), keyOf(0xffb7));
}
