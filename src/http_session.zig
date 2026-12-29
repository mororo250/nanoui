//! The NSURLSession a request's options ask for, on macOS and iOS. Without
//! options it is the shared one; each other combination has a session of its
//! own, made once.
const std = @import("std");
const objc = @import("objc.zig");

var lock: std.atomic.Mutex = .unlocked;
/// By the options' bits; the first, no options, stays empty.
var sessions: [4]?objc.Object = @splat(null);

pub fn get(manual_redirect: bool, caller_cookies: bool) objc.Object {
    const index = @as(usize, @intFromBool(manual_redirect)) | @as(usize, @intFromBool(caller_cookies)) << 1;
    if (index == 0) return objc.msg(objc.Object, objc.class("NSURLSession"), "sharedSession", .{});
    while (!lock.tryLock()) std.atomic.spinLoopHint();
    defer lock.unlock();
    if (sessions[index]) |made| return made;
    const made = make(manual_redirect, caller_cookies);
    sessions[index] = made;
    return made;
}

fn make(manual_redirect: bool, caller_cookies: bool) objc.Object {
    const kind = objc.class("NSURLSessionConfiguration");
    // With `caller_cookies`, ephemeral: nothing of it is written to disk.
    const config = if (caller_cookies)
        objc.msg(objc.Object, kind, "ephemeralSessionConfiguration", .{})
    else
        objc.msg(objc.Object, kind, "defaultSessionConfiguration", .{});
    if (caller_cookies) {
        objc.msg(void, config, "setHTTPCookieStorage:", .{@as(?objc.Object, null)});
        objc.msg(void, config, "setHTTPShouldSetCookies:", .{objc.NO});
        // NSHTTPCookieAcceptPolicyNever.
        objc.msg(void, config, "setHTTPCookieAcceptPolicy:", .{@as(objc.NSUInteger, 1)});
    }
    const delegate: ?objc.Object = if (manual_redirect) refuser() else null;
    const session = objc.msg(objc.Object, objc.class("NSURLSession"), "sessionWithConfiguration:delegate:delegateQueue:", .{ config, delegate, @as(?objc.Object, null) });
    // Kept for as long as the app runs.
    return objc.msg(objc.Object, session, "retain", .{});
}

/// A block taking the request to go on with, or nil for none.
const Completion = extern struct {
    isa: *anyopaque,
    flags: i32,
    reserved: i32,
    invoke: *const fn (*const Completion, ?objc.Object) callconv(.c) void,
};

/// A delegate that answers every redirect with nil, so that the task ends with
/// the 3xx itself.
fn refuser() objc.Object {
    const Delegate = struct {
        fn redirect(_: objc.Object, _: objc.SEL, _: ?objc.Object, _: ?objc.Object, _: ?objc.Object, _: ?objc.Object, completion: *const Completion) callconv(.c) void {
            completion.invoke(completion, null);
        }
    };
    const class = objc.defineClass(.{
        .name = "NanoUIHttpRedirects",
        .methods = &.{.{
            .name = "URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:",
            .imp = @ptrCast(&Delegate.redirect),
            .types = "v@:@@@@@?",
        }},
    });
    return objc.msg(objc.Object, class, "new", .{});
}
