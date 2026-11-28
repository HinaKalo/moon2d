//! moon.sys — time, frame info, platform, window control, clipboard, quitting and reloading.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const vm = @import("../lua/vm.zig");

pub const lua_name = "sys";

pub const lua_api = .{
    .time = time,
    .dt = dt,
    .tick_dt = tickDt,
    .alpha = alpha,
    .frame = frame,
    .tick = tick,
    .fps = fps,
    .quit = quit,
    .reload = reload,
    .platform = platform,
    .args = args,
    .memory = memory,
    .clock = clock,
    .clipboard = clipboard,
    .set_clipboard = setClipboard,
    .open_url = openUrl,
    .window_size = windowSize,
    .set_window_size = setWindowSize,
    .set_title = setTitle,
    .fullscreen = fullscreen,
    .is_fullscreen = isFullscreen,
    .focused = focused,
    .set_tick_rate = setTickRate,
    .log = logMsg,
    .log_lines = logLines,
    .identity = identity,
    .native_times = nativeTimes,
};

pub const lua_docs = .{
    .native_times = .{ "", "{prepare: number, present: number, after: number}", "Milliseconds the engine spent outside Lua in the last frame: hot reload and input (prepare), GPU submit and vsync (present), audio and screenshots (after)." },
    .time = .{ "", "number", "Seconds since start (advances in fixed ticks; deterministic)." },
    .dt = .{ "", "number", "Duration of the last rendered frame in seconds." },
    .tick_dt = .{ "", "number", "Fixed tick duration in seconds (1/tick_rate)." },
    .alpha = .{ "", "number", "Interpolation factor 0..1 between the last two ticks (use in draw)." },
    .frame = .{ "", "integer", "Rendered frame counter." },
    .tick = .{ "", "integer", "Fixed tick counter." },
    .fps = .{ "", "integer", "Frames per second." },
    .quit = .{ "code?: integer", "", "Quit after the current frame (with a process exit code, for tools and tests)." },
    .reload = .{ "", "", "Reload all Lua code after the current frame (like a hot reload)." },
    .platform = .{ "", "'windows'|'linux'|'macos'|'web'", "Platform name." },
    .args = .{ "", "string[]", "Extra command-line arguments passed to the game." },
    .memory = .{ "", "number", "Lua memory use in KiB." },
    .clock = .{ "", "number", "High resolution wall clock in seconds (for profiling, not gameplay)." },
    .clipboard = .{ "", "string", "Clipboard text." },
    .set_clipboard = .{ "text: string", "", "Set clipboard text." },
    .open_url = .{ "url: string", "", "Open a URL in the browser." },
    .window_size = .{ "", "integer, integer", "Window size in screen pixels." },
    .set_window_size = .{ "w: integer, h: integer", "", "Resize the window." },
    .set_title = .{ "title: string", "", "Window title." },
    .fullscreen = .{ "on?: boolean", "", "Enter/leave fullscreen (toggle without argument)." },
    .is_fullscreen = .{ "", "boolean", "Fullscreen state." },
    .focused = .{ "", "boolean", "Window has focus." },
    .set_tick_rate = .{ "hz: integer", "", "Change the fixed update rate (0 = one variable update per frame)." },
    .log = .{ "level: 'debug'|'info'|'warn'|'err', msg: string", "", "Write to the log (shown in the console overlay)." },
    .log_lines = .{ "n?: integer", "{level: string, text: string}[]", "Most recent log lines (oldest first)." },
    .identity = .{ "", "string", "Save identity (folder name) from conf.lua." },
};

fn time() f64 {
    return engine.time;
}
fn dt() f64 {
    return engine.frame_dt;
}
fn tickDt() f64 {
    return engine.tick_dt;
}
fn alpha() f64 {
    return engine.alpha;
}
fn frame() u64 {
    return engine.frame;
}
fn tick() u64 {
    return engine.tick;
}
fn fps() i32 {
    if (!engine.canDraw()) return 0;
    return rl.getFPS();
}
fn quit(code: ?i64) void {
    if (code) |cd| engine.exit_code_request = @intCast(std.math.clamp(cd, 0, 255));
    engine.quit_requested = true;
}
fn reload() void {
    engine.reload_requested = true;
}
fn platform() []const u8 {
    if (engine.is_web) return "web";
    return switch (@import("builtin").os.tag) {
        .windows => "windows",
        .linux => "linux",
        .macos => "macos",
        else => "other",
    };
}
fn args(l: *c.State) bind.Pushed {
    c.lua_createtable(l, @intCast(engine.run_opts.args.len), 0);
    for (engine.run_opts.args, 0..) |a, i| {
        bind.pushStr(l, a);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}
fn memory(l: *c.State) f64 {
    return vm.memoryKb(l);
}
fn nativeTimes() engine.NativeTimes {
    return engine.native_times;
}
fn clock() f64 {
    const ts = std.Io.Timestamp.now(engine.io, .awake);
    return @as(f64, @floatFromInt(ts.nanoseconds)) / 1e9;
}
fn clipboard() []const u8 {
    if (!engine.canDraw()) return "";
    return rl.getClipboardText();
}
fn setClipboard(t: [:0]const u8) void {
    if (engine.canDraw()) rl.setClipboardText(t);
}
fn openUrl(u: [:0]const u8) void {
    if (engine.canDraw()) rl.openURL(u);
}
fn windowSize() struct { i32, i32 } {
    if (!engine.canDraw()) return .{ engine.conf.width, engine.conf.height };
    return .{ rl.getScreenWidth(), rl.getScreenHeight() };
}
fn setWindowSize(w: i32, h: i32) void {
    if (engine.canDraw()) rl.setWindowSize(w, h);
}
fn setTitle(t: [:0]const u8) void {
    if (engine.canDraw()) rl.setWindowTitle(t);
}
fn fullscreen(on: ?bool) void {
    if (!engine.canDraw()) return;
    const want = on orelse !rl.isWindowFullscreen();
    if (want != rl.isWindowFullscreen()) {
        if (engine.is_web) rl.toggleFullscreen() else rl.toggleBorderlessWindowed();
        fullscreen_state = want;
    }
}
var fullscreen_state = false;
fn isFullscreen() bool {
    if (!engine.canDraw()) return false;
    return rl.isWindowFullscreen() or fullscreen_state;
}
fn focused() bool {
    if (!engine.canDraw()) return true;
    return rl.isWindowFocused();
}
fn setTickRate(hz: i32) void {
    engine.conf.tick_rate = @max(0, hz);
    // variable step keeps a nominal 1/60 so deterministic runs (--frames/--replay) still advance
    engine.tick_dt = if (hz > 0) 1.0 / @as(f64, @floatFromInt(hz)) else 1.0 / 60.0;
}
fn logMsg(level: log.Level, msg: []const u8) void {
    log.write(level, msg);
}
fn logLines(l: *c.State, n: ?i32) bind.Pushed {
    const total = log.len();
    const want: usize = @min(total, @as(usize, @intCast(@max(0, n orelse 64))));
    c.lua_createtable(l, @intCast(want), 0);
    for (0..want) |i| {
        const line = log.at(total - want + i);
        c.lua_createtable(l, 0, 2);
        bind.setStr(l, -1, "level", @tagName(line.level));
        bind.setStr(l, -1, "text", line.text());
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}
fn identity() []const u8 {
    return engine.conf.identity;
}
