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
/// Asks a `moon2d serve` main loop to stop from another thread (0 = keep running, else exit code + 1).
pub var server_stop: std.atomic.Value(u8) = .init(0);
pub threadlocal var reload_requested: bool = false;

/// Native time of the last frame outside Lua (milliseconds), for moon.prof: hot-reload polling and
/// input, the GPU submit/present, and the after-frame hooks (audio streaming, screenshots).
pub const NativeTimes = struct { prepare: f64 = 0, present: f64 = 0, after: f64 = 0 };
pub var native_times: NativeTimes = .{};

/// Monotonic clock in seconds.
pub fn now() f64 {
    const ts = std.Io.Timestamp.now(io, .awake);
    return @as(f64, @floatFromInt(ts.nanoseconds)) / 1e9;
}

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
    /// moon2d serve: run the game's server (headless, real time, no frame limit)
    serve: bool = false,
    /// headless runs keep wall-clock pace (network bots and tests); otherwise they run flat out
    realtime: bool = false,
    /// moon2d serve --bots N: start N headless clients of the same game (`-- <port> bot<i>`), stop
    /// the server when they have all exited, and fail if any of them failed
    bots: u32 = 0,
    bot_frames: u64 = 3600,
    /// --mount folders (bots started by `serve --bots` mount them too)
    mounts: []const []const u8 = &.{},
    /// --net-sim latency,jitter,loss: every connection's incoming events are delayed by latency
    /// +- jitter milliseconds; loss (percent) drops unreliable messages
    net_sim: ?[3]f64 = null,
    /// moon.update installs here instead of next to the executable (tests, portable layouts)
    install_dir: ?[]const u8 = null,
    port: u16 = 7777,
    /// moon2d serve --world NAME: run one persistent world room (saved under worlds/NAME/)
    world: ?[]const u8 = null,
    /// --new-world: start the world afresh even when a save exists (the old one is kept as .bak)
    new_world: bool = false,
    /// --seed N: seed of a new world
    world_seed: ?i64 = null,
    /// tests: exit with code 137 (like a kill) right after the Nth world save, or in the middle of
    /// the first one (after the temporary file is written, before it replaces the save)
    test_kill_after_saves: u32 = 0,
    test_kill_mid_save: bool = false,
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
