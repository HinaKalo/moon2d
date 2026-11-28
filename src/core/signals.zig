//! Servers end cleanly on Ctrl+C, a closed console window, SIGINT or SIGTERM: the request sets
//! `engine.server_stop`, the main loop leaves, rooms stop and save their worlds, and the process
//! exits. A second Ctrl+C while that runs is ignored (the save must not be cut off).
const std = @import("std");
const builtin = @import("builtin");
const engine = @import("engine.zig");

/// Set by app.zig when shutdown has finished; the console-close handler waits for it (Windows
/// ends the process when the handler returns).
pub var finished: std.atomic.Value(bool) = .init(false);

var requests: std.atomic.Value(u32) = .init(0);

fn request() void {
    if (requests.fetchAdd(1, .acq_rel) == 0) {
        // exit code 0: asked to stop
        _ = engine.server_stop.cmpxchgStrong(0, 1, .acq_rel, .acquire);
    }
}

const windows = struct {
    const CTRL_C_EVENT: u32 = 0;
    const CTRL_BREAK_EVENT: u32 = 1;
    const CTRL_CLOSE_EVENT: u32 = 2;
    const CTRL_LOGOFF_EVENT: u32 = 5;
    const CTRL_SHUTDOWN_EVENT: u32 = 6;
    extern "kernel32" fn SetConsoleCtrlHandler(handler: ?*const fn (u32) callconv(.winapi) i32, add: i32) callconv(.winapi) i32;
    extern "kernel32" fn Sleep(ms: u32) callconv(.winapi) void;

    fn handler(event: u32) callconv(.winapi) i32 {
        switch (event) {
            CTRL_C_EVENT, CTRL_BREAK_EVENT => {
                request();
                return 1;
            },
            CTRL_CLOSE_EVENT, CTRL_LOGOFF_EVENT, CTRL_SHUTDOWN_EVENT => {
                request();
                // the process ends when this returns (Windows allows about 5 s): wait for the saves
                var waited: u32 = 0;
                while (!finished.load(.acquire) and waited < 4800) : (waited += 50) Sleep(50);
                return 1;
            },
            else => return 0,
        }
    }
};

fn onSignal(_: std.posix.SIG) callconv(.c) void {
    request();
}

/// Install the handlers (servers only; games keep the default behavior).
pub fn install() void {
    switch (comptime builtin.os.tag) {
        .windows => _ = windows.SetConsoleCtrlHandler(windows.handler, 1),
        .linux, .macos, .freebsd, .openbsd, .netbsd => {
            var act: std.posix.Sigaction = .{
                .handler = .{ .handler = onSignal },
                .mask = std.posix.sigemptyset(),
                .flags = 0,
            };
            std.posix.sigaction(.INT, &act, null);
            std.posix.sigaction(.TERM, &act, null);
        },
        else => {},
    }
}

/// Number of stop requests so far (tests).
pub fn count() u32 {
    return requests.load(.acquire);
}
