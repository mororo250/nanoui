//! Synchronous browser boundary. JS copies published data before returning.
const std = @import("std");
const secret = @import("../ui/secret.zig");
const web = @import("web.zig");
const hits = @import("../ui/context_hits.zig");
const ui = @import("../ui/ui.zig");

extern "nanoui_web" fn semantics_enabled() bool;
extern "nanoui_web" fn publish_semantics(bytes: [*]const u8, len: usize) void;

const Item = struct {
    id: u64,
    role: ui.access.Role,
    label: []const u8,
    rect: ui.Rect,
    selected: bool,
    progress_percent: ?u8,
    enabled: bool,
    header: bool,
    password: bool,
    purpose: ui.TextFieldPurpose,
    file_picker: ?@import("file_bridge.zig").Descriptor,
    /// Something is painted over part of it: its node must not take the pointer.
    covered: bool,
    href: []const u8,
    /// A heading's level (0: assume 2) and the list or listbox it is in (0: none).
    level: u8,
    container: u64,
    /// A query field's listbox and its highlighted option (0: none).
    controls: u64,
    active_descendant: u64,
    /// An option's 1-based place among its listbox's options, and their count.
    position: u32,
    set_size: u32,
    expanded: ?bool,
    invalid: bool,
    modal: bool,
    search: bool,
    /// A combobox's chosen value, or a text field's text; never a password.
    value: []const u8,
    /// What describes the element.
    hint: []const u8,
    placeholder: []const u8,
};
const Focus = struct {
    id: u64,
    rect: ui.Rect,
    selection: []const u8,
    password: bool,
    /// The selection's ends in the text, in the DOM's UTF-16 units; both
    /// the caret's place when nothing is selected.
    start: usize,
    end: usize,
    /// The caret is at `start`.
    backward: bool,
};
var text_bytes: [64 * 1024]u8 = undefined;
var text_used: usize = 0;

/// Zeroes what the page typed or pasted, once no frame still reads it: it
/// may be a password.
pub fn wipeText() void {
    const s = web.active orelse return;
    if (s.ctx.input.ops.len > 0 or s.ctx.input.chars.len > 0) return;
    secret.wipe(text_bytes[0..text_used]);
    secret.wipe(&s.key_text);
    text_used = 0;
}

pub fn publish(s: *web.Surface) void {
    if (!semantics_enabled()) return;
    // Not the frame's own arena, which a frame that only scrolls does not reset.
    s.semantics_use.reset(&s.semantics_memory);
    const a = s.semantics_memory.allocator();
    var tree: std.ArrayList(ui.access.Element) = .empty;
    ui.access.tree(&s.ctx, a, &tree) catch return;
    const items = a.alloc(Item, tree.items.len) catch return;
    var buttons = s.files.buttons.valueIterator();
    while (buttons.next()) |button| button.published = false;
    for (items, tree.items) |*item, el| item.* = .{
        .id = el.id,
        .role = el.role,
        .label = el.label,
        .rect = el.rect,
        .selected = el.selected,
        .progress_percent = el.progress_percent,
        .enabled = el.enabled,
        .header = el.header,
        .password = el.password,
        .purpose = el.purpose,
        // A disabled bound button keeps its request; its node ignores clicks.
        .file_picker = if (el.role == .button) s.files.descriptor(el.id) else null,
        .covered = (el.href.len > 0 or el.role == .button and s.files.buttons.contains(el.id)) and hits.covered(&s.ctx, el.id),
        .href = el.href,
        .level = el.level,
        .container = el.container,
        .controls = el.controls,
        .active_descendant = el.active_descendant,
        .position = el.position,
        .set_size = el.set_size,
        .expanded = el.expanded,
        .invalid = el.invalid,
        .modal = el.modal,
        .search = el.search,
        .value = if (!el.password and (el.role == .combobox or el.role == .text_field)) el.value else "",
        .hint = el.hint,
        .placeholder = el.placeholder,
    };
    s.files.discardStale(s.gpa);
    const focused: ?Focus = if (s.ctx.focused_text) |f| blk: {
        const lo = @min(f.text.len, @min(f.anchor, f.caret));
        const hi = @min(f.text.len, @max(f.anchor, f.caret));
        break :blk .{
            .id = f.id,
            .rect = f.caret_rect,
            .selection = if (s.ctx.focused_password) "" else f.text[lo..hi],
            .password = s.ctx.focused_password,
            .start = utf16Length(f.text[0..lo]),
            .end = utf16Length(f.text[0..hi]),
            .backward = f.caret < f.anchor,
        };
    } else null;
    var out: std.Io.Writer.Allocating = .init(a);
    std.json.Stringify.value(.{
        .items = items,
        .focus = focused,
        .focused_id = s.ctx.focus,
        .announcement = s.ctx.access.announcement[0..s.ctx.access.announcement_len],
    }, .{ .emit_nonportable_numbers_as_strings = true }, &out.writer) catch return;
    s.ctx.access.announcement_len = 0;
    publish_semantics(out.written().ptr, out.written().len);
}

fn utf16Length(text: []const u8) usize {
    return std.unicode.calcUtf16LeLen(text) catch text.len;
}

/// The page's selected text, for the browser's own Copy: its length, and
/// where it is.
export fn nanoui_web_selection_len() usize {
    const s = web.active orelse return 0;
    return s.ctx.selection.text.items.len;
}

export fn nanoui_web_selection() ?[*]const u8 {
    const s = web.active orelse return null;
    return s.ctx.selection.text.items.ptr;
}

/// What the pointer is on at a point of the last frame, or 0.
export fn nanoui_web_hit_at(x: f32, y: f32) u64 {
    const s = web.active orelse return 0;
    const hit = hits.topHit(&s.ctx, .{ .x = x, .y = y }) orelse return 0;
    return hit.id;
}

export fn nanoui_web_text_buffer() [*]u8 {
    return &text_bytes;
}

/// `kind`: 0 typed, 1 cut, 2 pasted.
export fn nanoui_web_text(id: u64, len: usize, kind: u32) void {
    const s = web.active orelse return;
    text_used = @max(text_used, @min(len, text_bytes.len));
    const f = s.ctx.focused_text orelse return;
    if (s.ctx.focus != id or f.id != id or len > text_bytes.len) return;
    if (kind == 1) {
        const lo = @min(f.anchor, f.caret);
        const hi = @max(f.anchor, f.caret);
        if (s.ctx.focused_password or hi > f.text.len or lo == hi or
            !std.mem.eql(u8, f.text[lo..hi], text_bytes[0..len])) return;
        s.text_op[0] = .{ .command = .cut };
    } else {
        const bytes = text_bytes[0..len];
        if (!std.unicode.utf8ValidateSlice(bytes) or len == 0) return;
        s.text_op[0] = .{ .insert = bytes };
        // Its own undo step.
        if (kind == 2) s.ctx.paste_op = true;
    }
    s.ctx.input.ops = &s.text_op;
    s.ctx.input.ops_field = id;
    s.requestFrame();
}

export fn nanoui_web_access(id: u64, activate: bool) void {
    const s = web.active orelse return;
    // Check the current frame because the action waits in the host input queue.
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    var tree: std.ArrayList(ui.access.Element) = .empty;
    ui.access.tree(&s.ctx, arena.allocator(), &tree) catch return;
    for (tree.items) |item| {
        if (item.id != id or !item.enabled) continue;
        switch (item.role) {
            .text_field => if (activate) return,
            .button, .tab, .checkbox, .switch_toggle, .radio_button, .row, .option, .menu_button, .menu_item, .menu_item_checkbox, .menu_item_radio, .combobox, .link => {},
            else => return,
        }
        if (activate) {
            s.ctx.a11yPress(id);
        } else {
            s.ctx.focus = id;
            // Pointer gestures may focus the browser's hidden text editor.
            if (item.role != .text_field) s.ctx.focus_indicated = true;
        }
        s.requestFrame();
        return;
    }
}
