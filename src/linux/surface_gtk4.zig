//! The surface's GTK 4 side (issue #4): GTK 4 draws a drawing area through
//! a draw function and sends input through event controllers (raw button
//! and touch events, motion, scroll, keys, focus) instead of GTK 3's event
//! signals. The key controller offers each event to the IM first. Its
//! commit and preedit signals go to ime.zig, and unhandled presses go to
//! the same keyPress as GTK 3.
const gtk = @import("gtk.zig");
const titlebar = @import("titlebar.zig");
const ime = @import("ime.zig");
const surface = @import("surface.zig");
const keys = @import("surface_keys.zig");
const Surface = surface.Surface;

/// Sets up drawing and input: a GL area draws in "render" and starts OpenGL when realized; a
/// drawing area through its draw function.
pub fn attachArea(s: *Surface) void {
    const g4 = &gtk.v4api;
    const area = s.area;
    g4.gtk_widget_set_focusable(area, 1);
    if (s.gl) {
        gtk.connect(area, "render", @ptrCast(&onRender), s);
        gtk.connect(area, "realize", @ptrCast(&onRealize), s);
    } else g4.gtk_drawing_area_set_draw_func(area, onDraw, s, null);
    gtk.connect(area, "resize", @ptrCast(&onResize), s);
    // Only GTK's count of a double or triple click is read from the gesture:
    // it follows one button, and a second one resets it, losing that press
    // and both releases. In the capture phase, so that it counts a press
    // before `onEvent` sees it.
    const click = g4.gtk_gesture_click_new();
    g4.gtk_gesture_single_set_button(click, 0);
    g4.gtk_event_controller_set_propagation_phase(click, 1);
    gtk.connect(click, "pressed", @ptrCast(&onCounted), s);
    g4.gtk_widget_add_controller(area, click);
    const raw = g4.gtk_event_controller_legacy_new();
    gtk.connect(raw, "event", @ptrCast(&onEvent), s);
    g4.gtk_widget_add_controller(area, raw);
    const motion = g4.gtk_event_controller_motion_new();
    gtk.connect(motion, "motion", @ptrCast(&onMotion), s);
    gtk.connect(motion, "leave", @ptrCast(&onLeave), s);
    g4.gtk_widget_add_controller(area, motion);
    // Both axes (vertical 1, horizontal 2).
    const scroll = g4.gtk_event_controller_scroll_new(3);
    gtk.connect(scroll, "scroll", @ptrCast(&onScroll), s);
    g4.gtk_widget_add_controller(area, scroll);
    const key = g4.gtk_event_controller_key_new();
    s.ime_state.controller = key;
    g4.gtk_event_controller_key_set_im_context(key, s.im);
    gtk.connect(key, "key-pressed", @ptrCast(&onKey), s);
    g4.gtk_widget_add_controller(area, key);
    // The input method takes printable keys before `key-pressed` above, and
    // may take releases: these are seen on the way down.
    const capture = g4.gtk_event_controller_key_new();
    s.key_capture = capture;
    g4.gtk_event_controller_set_propagation_phase(capture, 1);
    gtk.connect(capture, "key-pressed", @ptrCast(&onKeyCapture), s);
    gtk.connect(capture, "key-released", @ptrCast(&onKeyRelease), s);
    g4.gtk_widget_add_controller(area, capture);
    const focus = g4.gtk_event_controller_focus_new();
    gtk.connect(focus, "enter", @ptrCast(&onFocusIn), s);
    gtk.connect(focus, "leave", @ptrCast(&onFocusOut), s);
    g4.gtk_widget_add_controller(area, focus);
    ime.setClient(s, true);
}

fn onRealize(_: *gtk.Widget, data: ?*anyopaque) callconv(.c) void {
    surface.glStart(of(data));
}

fn onRender(_: *gtk.Widget, _: *anyopaque, data: ?*anyopaque) callconv(.c) c_int {
    return @intFromBool(surface.glRender(of(data)));
}

fn of(data: ?*anyopaque) *Surface {
    return @ptrCast(@alignCast(data));
}

fn onDraw(_: *gtk.Widget, cr: *anyopaque, _: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
    _ = surface.paint(of(data), cr);
}

fn onResize(area: *gtk.Widget, _: c_int, _: c_int, data: ?*anyopaque) callconv(.c) void {
    surface.resized(of(data), area);
}

/// The pointer at (x, y), with the modifiers `controller`'s event had.
fn at(s: *Surface, controller: *anyopaque, x: f64, y: f64) void {
    s.pointerAt(x, y, gtk.v4api.gtk_event_controller_get_current_event_state(controller));
}

fn onCounted(_: *anyopaque, n_press: c_int, _: f64, _: f64, data: ?*anyopaque) callconv(.c) void {
    of(data).clicks = @intCast(@max(1, n_press));
}

/// The presses and releases of the mouse's buttons and of the first finger.
/// Always lets the event go on.
fn onEvent(_: *anyopaque, e: *gtk.Event, data: ?*anyopaque) callconv(.c) c_int {
    const s = of(data);
    const g4 = &gtk.v4api;
    // GDK_BUTTON_PRESS, _RELEASE, GDK_TOUCH_BEGIN and _END.
    const down, const touch = switch (gtk.api.gdk_event_get_event_type(e)) {
        2 => .{ true, false },
        3 => .{ false, false },
        17 => .{ true, true },
        19 => .{ false, true },
        else => return 0,
    };
    // A finger is the left button; further ones are not heard of.
    if (touch and g4.gdk_touch_event_get_emulating_pointer(e) == 0) return 0;
    const button = if (touch) 1 else g4.gdk_button_event_get_button(e);
    const point = pointOf(s, e) orelse return 0;
    if (down) gtk.api.gtk_widget_grab_focus(s.area);
    const state = g4.gdk_event_get_modifier_state(e);
    s.pointerAt(point.x, point.y, state);
    if (!down) {
        _ = surface.buttonUp(s, button);
        return 0;
    }
    // None for a press the gesture did not take: a second button's.
    const count = @max(1, s.clicks);
    s.clicks = 0;
    _ = surface.buttonDown(s, button, state, .{ .count = count, .double = count % 2 == 0 });
    return 0;
}

/// Where `e` is in the area: GDK says where in the window's surface.
fn pointOf(s: *Surface, e: *gtk.Event) ?gtk.Point {
    const g4 = &gtk.v4api;
    var x: f64 = 0;
    var y: f64 = 0;
    if (g4.gdk_event_get_position(e, &x, &y) == 0) return null;
    const native = g4.gtk_widget_get_native(s.area) orelse return null;
    // The window's shadow and border lie between the surface and its widget.
    var left: f64 = 0;
    var top: f64 = 0;
    g4.gtk_native_get_surface_transform(native, &left, &top);
    const in: gtk.Point = .{ .x = @floatCast(x - left), .y = @floatCast(y - top) };
    var out: gtk.Point = .{ .x = 0, .y = 0 };
    if (g4.gtk_widget_compute_point(native, s.area, &in, &out) == 0) return null;
    return out;
}

fn onMotion(controller: *anyopaque, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
    const s = of(data);
    const state = gtk.v4api.gtk_event_controller_get_current_event_state(controller);
    s.pointerAt(x, y, state);
    surface.moved(s, state);
}

fn onLeave(_: *anyopaque, data: ?*anyopaque) callconv(.c) void {
    surface.left(of(data));
}

fn onScroll(_: *anyopaque, _: f64, dy: f64, data: ?*anyopaque) callconv(.c) c_int {
    // In lines of about 40 pixels, as GTK 3's smooth deltas; up is negative.
    surface.scrolled(of(data), @floatCast(-dy * 40));
    return 1;
}

fn onKey(_: *anyopaque, keyval: c_uint, _: c_uint, state: c_uint, data: ?*anyopaque) callconv(.c) c_int {
    return @intFromBool(surface.keyPress(of(data), keyval, state, null));
}

fn onKeyCapture(_: *anyopaque, keyval: c_uint, _: c_uint, state: c_uint, data: ?*anyopaque) callconv(.c) c_int {
    return @intFromBool(keys.offerPrintable(of(data), keyval, state));
}

fn onKeyRelease(_: *anyopaque, keyval: c_uint, _: c_uint, state: c_uint, data: ?*anyopaque) callconv(.c) void {
    keys.keyRelease(of(data), keyval, state);
}

fn onFocusIn(_: *anyopaque, data: ?*anyopaque) callconv(.c) void {
    const s = of(data);
    ime.focusIn(s);
    s.ctx.input.window_active = s.window.isFocused();
    s.frame();
}

fn onFocusOut(_: *anyopaque, data: ?*anyopaque) callconv(.c) void {
    const s = of(data);
    ime.focusOut(s);
    keys.releaseKeys(s);
    s.ctx.input.window_active = false;
    s.frame();
}
