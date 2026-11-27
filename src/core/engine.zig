//! Process-wide engine context. Everything the native modules share lives here, in plain sight.
const std = @import("std");
const util = @import("util.zig");
const build_options = @import("build_options");
const c = @import("../lua/c.zig");
const Vfs = @import("vfs.zig").Vfs;

pub const is_web = build_options.web;
pub const version = build_options.version;

pub const ScaleMode = enum { pixel, fit, stretch, none };
pub const Filter = enum { nearest, linear };

/// Values read from the game's conf.lua (all optional).
pub const Conf = struct {
    title: []const u8 = "moon2d",
    width: i32 = 640,
    height: i32 = 360,
    scale: f32 = 2,
    scale_mode: ScaleMode = .pixel,
    filter: Filter = .nearest,
    resizable: bool = true,
    vsync: bool = true,
    fullscreen: bool = false,
    high_dpi: bool = false,
    msaa: bool = false,
    fps: i32 = 0,
    /// Fixed update rate in Hz. 0 = variable step (update once per frame).
    tick_rate: i32 = 60,
    max_ticks_per_frame: i32 = 5,
    identity: []const u8 = "moon2d",
    font: ?[]const u8 = null,
    /// default text size; the built-in font is a 10px bitmap font, so 10/20 look crisp
    font_size: i32 = 10,
    /// Draw text printed onto the game canvas at the window's real resolution instead of the canvas
    /// resolution: small text (CJK especially) stays sharp in low-resolution pixel-art games. Such
    /// text is composited after the canvas (and its post effects), so it is always on top.
    hires_text: bool = false,
    audio: bool = true,
    debug: bool = true,
    hot_reload: bool = true,
    seed: ?i64 = null,
    exit_key: ?[]const u8 = null,
};

pub var gpa: std.mem.Allocator = undefined;
pub var io: std.Io = undefined;
pub var arena_state: std.heap.ArenaAllocator = undefined;
/// Long-lived strings (conf values, paths).
pub var arena: std.mem.Allocator = undefined;

pub var env: ?*std.process.Environ.Map = null;

pub fn getEnv(key: []const u8) ?[]const u8 {
    const m = env orelse return null;
    return m.get(key);
}

pub var conf: Conf = .{};
pub var vfs: Vfs = undefined;
pub var headless: bool = false;
pub var window_open: bool = false;
pub var audio_open: bool = false;
// Per-VM state is thread-local: a server runs one Lua VM per room, each on its own thread, and
// every VM sees its own clock. The main thread's values are the game's.

/// The Lua VM of the current thread.
pub threadlocal var L: ?*c.State = null;

/// Frame / tick counters, set by app.zig (and by each room thread on a server).
pub threadlocal var frame: u64 = 0;
pub threadlocal var tick: u64 = 0;
pub threadlocal var time: f64 = 0;
pub threadlocal var tick_dt: f64 = 1.0 / 60.0;
pub threadlocal var frame_dt: f64 = 0;
pub threadlocal var alpha: f64 = 0;
pub threadlocal var quit_requested: bool = false;
/// Process exit code asked for by moon.sys.quit(code) (tools, tests); the app may raise it.
pub var exit_code_request: u8 = 0;
pub threadlocal var reload_requested: bool = false;

/// Command-line options that influence runtime behavior.
pub const RunOptions = struct {
    game_path: []const u8 = ".",
    headless: bool = false,
    frames: ?u64 = null,
    screenshot: ?[]const u8 = null,
    record: ?[]const u8 = null,
    replay: ?[]const u8 = null,
    test_dir: ?[]const u8 = null,
    save_dir: ?[]const u8 = null,
    /// run a Lua tool from moon.tools instead of the game (moon2d check / locale / test)
    tool: ?[]const u8 = null,
    args: []const []const u8 = &.{},
};
pub var run_opts: RunOptions = .{};

pub fn init(alloc: std.mem.Allocator, the_io: std.Io) void {
    gpa = alloc;
    io = the_io;
    arena_state = std.heap.ArenaAllocator.init(alloc);
    arena = arena_state.allocator();
}

var arena_lock: util.SpinLock = .{};

pub fn dupe(s: []const u8) []const u8 {
    arena_lock.lock();
    defer arena_lock.unlock();
    return arena.dupe(u8, s) catch @panic("out of memory");
}

pub fn dupeZ(s: []const u8) [:0]const u8 {
    arena_lock.lock();
    defer arena_lock.unlock();
    return util.dupeZ(arena, s) catch @panic("out of memory");
}

/// True when GPU-backed drawing is possible.
pub fn canDraw() bool {
    return window_open and !headless;
}
