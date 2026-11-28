//! Main loop. The order of a frame, start to finish:
//!
//!   poll files (hot reload) -> input.frameBegin
//!   N fixed ticks:  input.tickBegin -> moon._tick(dt)
//!   moon._frame(dt)                      (once per frame, variable dt)
//!   draw: gfx.beginFrame -> moon._draw(alpha) -> gfx.endFrame (present) -> moon._overlay() (window space)
//!   audio.update
//!
//! The Lua side of each hook lives in runtime/moon/boot.lua, so the whole loop is readable code.
const std = @import("std");
const util = @import("util.zig");
const rl = @import("raylib");
const engine = @import("engine.zig");
const log = @import("log.zig");
const web = @import("web.zig");
const c = @import("../lua/c.zig");
const bind = @import("../lua/bind.zig");
const vm = @import("../lua/vm.zig");
const gfx = @import("../modules/gfx.zig");
const font = @import("../modules/font.zig");
const input = @import("../modules/input.zig");
const hooks = @import("../modules/hooks.zig");
const jobs = @import("jobs.zig");
const signals = @import("signals.zig");
const net = @import("../modules/net.zig");

var state: enum { booting, running, failed } = .booting;
var accumulator: f64 = 0;
var reload_timer: f64 = 0;
var exit_code: u8 = 0;
var deterministic = false;
var saved_state: ?[]u8 = null;

// ---------------------------------------------------------------- conf.lua
fn loadConf(l: *c.State) void {
    if (!engine.vfs.exists("conf.lua")) return;
    vm.runFileResult(l, "conf.lua") catch {
        log.err("conf.lua failed; using defaults", .{});
        return;
    };
    defer c.lua_pop(l, 1);
    if (c.lua_type(l, -1) != c.TTABLE) {
        log.warn("conf.lua should return a table", .{});
        return;
    }
    const t = c.lua_gettop(l);
    // protected read so a bad value reports instead of aborting
    c.lua_pushcfunction(l, struct {
        fn read(ls: ?*c.State) callconv(.c) c_int {
            const s = ls.?;
            var conf = bind.getStruct(s, engine.Conf, 1);
            // strings point into Lua memory: copy them
            conf.title = engine.dupe(conf.title);
            conf.identity = engine.dupe(conf.identity);
            if (conf.font) |f| conf.font = engine.dupe(f);
            if (conf.exit_key) |k| conf.exit_key = engine.dupe(k);
            engine.conf = conf;
            return 0;
        }
    }.read);
    c.lua_pushvalue(l, t);
    vm.pcall(l, 1, 0) catch log.err("invalid conf.lua: {s}", .{vm.last_error});
}

// ---------------------------------------------------------------- lifecycle
fn saveRootPath() []const u8 {
    if (engine.is_web) return "/save";
    if (engine.run_opts.save_dir) |d| return d;
    if (engine.headless and engine.run_opts.test_dir != null) return ".moon-test-save";
    if (engine.getEnv("APPDATA")) |appdata| {
        return std.fmt.allocPrint(engine.arena, "{s}/moon2d/{s}", .{ appdata, engine.conf.identity }) catch "save";
    }
    if (engine.getEnv("HOME")) |home| {
        return std.fmt.allocPrint(engine.arena, "{s}/.local/share/moon2d/{s}", .{ home, engine.conf.identity }) catch "save";
    }
    return "save";
}

fn openWindow() void {
    if (engine.headless) return;
    const conf = engine.conf;
    rl.setTraceLogLevel(.warning);
    var flags: rl.ConfigFlags = .{};
    flags.window_resizable = conf.resizable;
    flags.vsync_hint = conf.vsync;
    flags.msaa_4x_hint = conf.msaa;
    flags.window_highdpi = conf.high_dpi;
    if (engine.run_opts.screenshot != null and engine.run_opts.frames != null) flags.window_hidden = true;
    rl.setConfigFlags(flags);
    const sc = if (conf.scale_mode == .none) 1 else conf.scale;
    const w: i32 = @intFromFloat(@as(f32, @floatFromInt(conf.width)) * sc);
    const h: i32 = @intFromFloat(@as(f32, @floatFromInt(conf.height)) * sc);
    const title = engine.dupeZ(conf.title);
    rl.initWindow(w, h, title);
    engine.window_open = rl.isWindowReady();
    if (!engine.window_open) {
        log.err("could not open a window; running headless", .{});
        engine.headless = true;
        return;
    }
    rl.setWindowMinSize(@min(w, conf.width), @min(h, conf.height));
    // The browser callback owns pacing. Raylib's wait uses emscripten_sleep.
    if (engine.is_web) rl.setTargetFPS(0) else if (conf.fps > 0) rl.setTargetFPS(conf.fps);
    // Esc should not close the game unless asked for
    rl.setExitKey(.null);
    if (conf.exit_key) |k| {
        if (input.parseSource(k)) |s| if (s.kind == .key) rl.setExitKey(@fromBackingInt(@intCast(@as(c_int, s.code))));
    }
    if (conf.fullscreen) {
        if (engine.is_web) rl.toggleFullscreen() else rl.toggleBorderlessWindowed();
    }
}

/// Create the VM, read conf.lua (first boot only), and boot the runtime + game.
fn startLua(first: bool) !void {
    const l = try vm.create();
    if (first) {
        loadConf(l);
        engine.tick_dt = if (engine.conf.tick_rate > 0) 1.0 / @as(f64, @floatFromInt(engine.conf.tick_rate)) else 1.0 / 60.0;
        openWindow();
        hooks.afterWindow();
        // the module tables captured `headless` at creation; refresh it
        _ = c.lua_getglobal(l, "moon");
        c.lua_pushboolean(l, @intFromBool(engine.headless));
        c.lua_setfield(l, -2, "headless");
        c.lua_pop(l, 1);
        engine.vfs.setSaveRoot(saveRootPath()) catch |e| log.warn("save directory unavailable: {s}", .{@errorName(e)});
        if (engine.is_web) web.mountSaveFs();
    }
    // seed
    const seed: i64 = if (engine.run_opts.replay != null) input.rec_seed else engine.conf.seed orelse @truncate(std.Io.Timestamp.now(engine.io, .real).nanoseconds);
    _ = c.lua_getglobal(l, "moon");
    c.lua_pushinteger(l, seed);
    c.lua_setfield(l, -2, "seed");
    c.lua_pushboolean(l, @intFromBool(engine.conf.debug and !engine.headless));
    c.lua_setfield(l, -2, "debug_enabled");
    if (engine.run_opts.tool) |t| {
        bind.pushStr(l, t);
        c.lua_setfield(l, -2, "_tool");
    }
    if (engine.run_opts.serve) {
        c.lua_pushinteger(l, engine.run_opts.port);
        c.lua_setfield(l, -2, "_serve");
        // serve --world NAME [--new-world] [--seed N]
        c.lua_createtable(l, 0, 3);
        if (engine.run_opts.world) |w| bind.setStr(l, -1, "world", w);
        if (engine.run_opts.new_world) bind.setBool(l, -1, "new_world", true);
        if (engine.run_opts.world_seed) |s| bind.setInt(l, -1, "seed", s);
        c.lua_setfield(l, -2, "_serve_opts");
    }
    if (saved_state) |s| {
        bind.pushStr(l, s);
        c.lua_setfield(l, -2, "_saved_state");
        engine.gpa.free(s);
        saved_state = null;
    }
    c.lua_pop(l, 1);
    if (first and engine.run_opts.record != null) input.startRecording(engine.run_opts.record.?, seed);

    try vm.boot(l);
    _ = try vm.callMoon(l, "_load", &.{});
    input.snapshotActionNames();
}

fn stopLua() void {
    const l = engine.L orelse return;
    // ask the game for state to carry over (moon.state serialized by boot.lua)
    if (c.lua_getglobal(l, "moon") == c.TTABLE) {
        if (c.lua_getfield(l, -1, "_serialize_state") == c.TFUNCTION) {
            vm.pcall(l, 0, 1) catch {
                c.lua_pushnil(l);
            };
            if (bind.toStr(l, -1)) |s| saved_state = engine.gpa.dupe(u8, s) catch null;
        }
        c.lua_pop(l, 1);
    }
    c.lua_pop(l, 1);
    vm.destroy(l);
    jobs.onLuaReload();
    input.onLuaReload();
    hooks.onLuaReload();
}

fn reloadLua() void {
    log.info("--- reloading Lua ---", .{});
    if (engine.L != null) stopLua();
    accumulator = 0;
    startLua(false) catch {
        state = .failed;
        return;
    };
    state = .running;
}

fn fail() void {
    state = .failed;
    if (engine.headless) {
        exit_code = 1;
        engine.quit_requested = true;
    }
}

/// Background job results (HTTP...) reach Lua at the start of a tick.
fn deliverJobs() void {
    const l = engine.L orelse return;
    jobs.deliver(l) catch fail();
}

fn call(name: [:0]const u8, args: []const f64) void {
    const l = engine.L orelse return;
    _ = vm.callMoon(l, name, args) catch fail();
}

// ---------------------------------------------------------------- frame
fn reloadsGame(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    for ([_][]const u8{ ".lua", ".json", ".ldtk", ".tmj", ".tmx", ".csv", ".tsv", ".aseprite", ".ase" }) |e| {
        if (std.ascii.eqlIgnoreCase(ext, e)) return true;
    }
    return false;
}

fn pollHotReload(dt: f64) void {
    if (!engine.conf.hot_reload or engine.is_web or engine.headless) return;
    reload_timer += dt;
    if (reload_timer < 0.4) return;
    reload_timer = 0;
    const changed = engine.vfs.changedFiles(engine.gpa) catch return;
    defer engine.gpa.free(changed);
    var lua_changed = false;
    for (changed) |p| {
        if (reloadsGame(p)) {
            // scripts, and data the game reads when it loads (tables, maps): restart the VM
            log.info("changed: {s}", .{p});
            lua_changed = true;
        } else {
            gfx.onFileChanged(p);
            font.onFileChanged(p);
            hooks.onFileChanged(p);
        }
    }
    if (lua_changed) engine.reload_requested = true;
}

fn frameStep() void {
    // Raylib's web WindowShouldClose sleeps; Emscripten invokes this callback instead.
    if (!engine.is_web and engine.canDraw() and rl.windowShouldClose()) engine.quit_requested = true;
    if (engine.is_web and web.saveFsState() == 0) {
        // wait for IndexedDB before running the game
        rl.beginDrawing();
        rl.clearBackground(rl.Color.black);
        rl.endDrawing();
        return;
    }
    if (state == .booting) {
        state = .running;
        startLua(false) catch {
            fail();
        };
    }

    var dt: f64 = if (engine.canDraw()) rl.getFrameTime() else engine.tick_dt;
    if (deterministic) dt = engine.tick_dt;
    dt = std.math.clamp(dt, 0, 0.25);
    engine.frame_dt = dt;
    engine.frame += 1;

    const t_prepare = engine.now();
    pollHotReload(dt);
    if (engine.reload_requested) {
        engine.reload_requested = false;
        reloadLua();
    }

    input.frameBegin();
    engine.native_times.prepare = (engine.now() - t_prepare) * 1000;

    if (state == .running) {
        if (engine.conf.tick_rate > 0) {
            accumulator += dt;
            var n: i32 = 0;
            while (accumulator >= engine.tick_dt and state == .running) {
                if (n >= engine.conf.max_ticks_per_frame) {
                    accumulator = 0; // drop time instead of spiraling
                    break;
                }
                input.tickBegin();
                engine.tick += 1;
                engine.time += engine.tick_dt;
                deliverJobs();
                if (state == .running) call("_tick", &.{engine.tick_dt});
                accumulator -= engine.tick_dt;
                n += 1;
            }
            engine.alpha = if (engine.tick_dt > 0) accumulator / engine.tick_dt else 0;
        } else {
            input.tickBegin();
            engine.tick += 1;
            engine.time += dt;
            deliverJobs();
            if (state == .running) call("_tick", &.{dt});
            engine.alpha = 1;
        }
        if (state == .running) call("_frame", &.{dt});
    } else if (engine.canDraw()) {
        if (rl.isKeyPressed(.f5) or (rl.isKeyDown(.left_control) and rl.isKeyPressed(.r))) engine.reload_requested = true;
        if (rl.isKeyDown(.left_control) and rl.isKeyPressed(.c)) {
            const z = util.dupeZ(engine.gpa, vm.last_error) catch null;
            if (z) |s| {
                rl.setClipboardText(s);
                engine.gpa.free(s);
            }
        }
    }

    if (engine.canDraw()) {
        rl.beginDrawing();
        gfx.beginFrame();
        if (state == .running) call("_draw", &.{engine.alpha});
        gfx.endFrame();
        if (state == .running) call("_overlay", &.{});
        gfx.endOverlay();
        if (state == .failed) drawErrorScreen();
        const t_present = engine.now();
        rl.endDrawing();
        engine.native_times.present = (engine.now() - t_present) * 1000;
    }
    const t_after = engine.now();
    hooks.afterFrame(dt);
    engine.native_times.after = (engine.now() - t_after) * 1000;

    if (engine.run_opts.frames) |limit| {
        if (engine.frame >= limit) engine.quit_requested = true;
        if (engine.run_opts.screenshot) |p| {
            if (engine.frame + 1 == limit) gfx.requestScreenshotFile(p);
        }
    }
    if (input.replayDone() and engine.run_opts.frames == null) {
        if (input.replay_mismatch) |t| {
            log.err("replay finished: diverged at tick {d}", .{t});
            exit_code = 2;
        } else log.info("replay finished: no divergence", .{});
        engine.quit_requested = true;
    }
}

fn webFrame() callconv(.c) void {
    frameStep();
    if (engine.quit_requested) {
        // browsers keep the page; headless runs (Node smoke tests) exit with the game's status
        shutdown();
        web.cancelMainLoop();
        if (engine.headless) web.exit(exit_code);
    }
}

// ---------------------------------------------------------------- error screen
fn drawErrorScreen() void {
    const sw = rl.getScreenWidth();
    rl.drawRectangle(0, 0, sw, rl.getScreenHeight(), .{ .r = 24, .g = 18, .b = 30, .a = 245 });
    rl.drawText("Lua error", 24, 20, 30, .{ .r = 255, .g = 110, .b = 110, .a = 255 });
    rl.drawText("F5 or save a file to reload  -  Ctrl+C copies the message", 24, 58, 16, rl.Color.light_gray);
    var y: i32 = 92;
    var it = std.mem.splitScalar(u8, vm.last_error, '\n');
    var buf: [512]u8 = undefined;
    while (it.next()) |line| {
        if (y > rl.getScreenHeight() - 20) break;
        const expanded = std.mem.replaceOwned(u8, engine.gpa, line, "\t", "    ") catch continue;
        defer engine.gpa.free(expanded);
        const n = @min(expanded.len, buf.len - 1);
        @memcpy(buf[0..n], expanded[0..n]);
        buf[n] = 0;
        rl.drawText(buf[0..n :0], 24, y, 16, rl.Color.white);
        y += 20;
    }
}

// ---------------------------------------------------------------- entry
pub fn run() u8 {
    engine.headless = engine.run_opts.headless;
    deterministic = engine.run_opts.frames != null or engine.run_opts.record != null or engine.run_opts.replay != null or engine.headless;
    // servers and real-time bots talk to the network: wall-clock time, asynchronous jobs
    if (engine.run_opts.serve or engine.run_opts.realtime) deterministic = false;
    jobs.synchronous = deterministic;
    if (engine.run_opts.replay) |p| {
        input.loadReplay(p) catch |e| {
            log.err("cannot load replay {s}: {s}", .{ p, @errorName(e) });
            input.shutdown();
            return 1;
        };
        if (engine.run_opts.args.len == 0) engine.run_opts.args = input.replay_args;
    }

    net.room_runner = runRoom;
    if (engine.run_opts.net_sim) |v| net.setDefaultSim(v);
    startLua(true) catch {
        fail();
    };
    if (state != .failed) state = .running;

    var pacer: Pacer = .{};
    if (engine.run_opts.serve or engine.run_opts.realtime) finerTimers();
    if (engine.run_opts.serve) {
        if (comptime !engine.is_web) signals.install();
        @import("vfs.zig").Vfs.test_kill_after_saves = engine.run_opts.test_kill_after_saves;
        @import("vfs.zig").Vfs.test_kill_mid_save = engine.run_opts.test_kill_mid_save;
        if (comptime !engine.is_web) {
            if (engine.run_opts.bots > 0 and state == .running) {
                const t = std.Thread.spawn(.{}, runBots, .{}) catch null;
                if (t) |th| th.detach();
            }
        }
        // a server: tick in real time until asked to quit
        while (!engine.quit_requested) {
            const stop = engine.server_stop.load(.acquire);
            if (stop > 0) {
                exit_code = stop - 1;
                break;
            }
            if (!pacer.due()) continue;
            frameStep();
            if (state == .failed) {
                exit_code = 1;
                break;
            }
        }
        if (signals.count() > 0) log.info("server: stopping (rooms save their worlds first)", .{});
        shutdown();
        signals.finished.store(true, .release);
        return @max(exit_code, engine.exit_code_request);
    }

    if (engine.is_web) {
        web.setMainLoop(webFrame);
        return 0;
    }

    if (engine.headless and engine.run_opts.frames == null and engine.run_opts.replay == null) {
        // headless without a frame budget: run one tick (scripts, tests) and exit
        engine.run_opts.frames = 1;
    }
    const paced = engine.headless and engine.run_opts.realtime;
    while (!engine.quit_requested) {
        if (paced and !pacer.due()) continue;
        frameStep();
        if (paced and state == .failed) {
            exit_code = 1;
            break;
        }
    }
    shutdown();
    return @max(exit_code, engine.exit_code_request);
}

/// moon2d serve --bots N: N headless real-time clients of this game connect to this server.
fn runBots() void {
    const io = engine.io;
    const a = engine.gpa;
    const opts = engine.run_opts;
    const self_exe = std.process.executablePathAlloc(io, a) catch {
        engine.server_stop.store(2, .release);
        return;
    };
    defer a.free(self_exe);
    var port_buf: [8]u8 = undefined;
    const port = std.fmt.bufPrint(&port_buf, "{d}", .{opts.port}) catch "7777";
    var frames_buf: [24]u8 = undefined;
    const frames = std.fmt.bufPrint(&frames_buf, "{d}", .{opts.bot_frames}) catch "3600";
    var children: [32]?std.process.Child = @splat(null);
    const n = @min(opts.bots, children.len);
    var failed: u32 = 0;
    for (0..n) |i| {
        var name_buf: [16]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "bot{d}", .{i + 1}) catch "bot";
        var argv: std.ArrayList([]const u8) = .empty;
        defer argv.deinit(a);
        // every bot has its own save folder: its own prefs, device key and identity
        var dir_buf: [64]u8 = undefined;
        const save_dir = std.fmt.bufPrint(&dir_buf, ".moon-test-save/bots/{s}", .{name}) catch ".moon-test-save/bots";
        argv.appendSlice(a, &.{ self_exe, opts.game_path, "--headless", "--realtime", "--frames", frames, "--save-dir", save_dir }) catch {};
        if (opts.install_dir) |d| argv.appendSlice(a, &.{ "--install-dir", d }) catch {};
        for (opts.mounts) |m| argv.appendSlice(a, &.{ "--mount", m }) catch {};
        argv.appendSlice(a, &.{ "--", port, name }) catch {};
        children[i] = std.process.spawn(io, .{ .argv = argv.items }) catch |e| blk: {
            log.err("bot {d}: cannot start: {s}", .{ i + 1, @errorName(e) });
            failed += 1;
            break :blk null;
        };
    }
    for (0..n) |i| {
        if (children[i]) |*ch| {
            const term = ch.wait(io) catch {
                failed += 1;
                continue;
            };
            if (!term.success()) {
                log.err("bot{d} failed", .{i + 1});
                failed += 1;
            }
        }
    }
    if (failed > 0) {
        log.err("bots: {d} of {d} failed", .{ failed, n });
        engine.server_stop.store(2, .release);
    } else {
        log.info("bots: all {d} finished", .{n});
        engine.server_stop.store(1, .release);
    }
}

/// Real-time pacing for servers, room threads and --realtime runs: ticks are due on a fixed
/// schedule; a late tick runs at once (catching up, at most a few behind) and an early loop sleeps
/// until the next deadline. Averages exactly the tick rate even when the OS sleeps coarsely.
const Pacer = struct {
    next: i96 = 0,

    fn due(p: *Pacer) bool {
        const now_ns = std.Io.Timestamp.now(engine.io, .awake).nanoseconds;
        const budget: i96 = @intFromFloat(engine.tick_dt * std.time.ns_per_s);
        if (p.next == 0) p.next = now_ns;
        if (now_ns >= p.next) {
            p.next += budget;
            // far behind (a stall): drop the backlog instead of spiraling
            if (now_ns - p.next > budget * 5) p.next = now_ns + budget;
            return true;
        }
        engine.io.sleep(.{ .nanoseconds = p.next - now_ns }, .awake) catch {};
        return false;
    }
};

/// Windows sleeps in ~15.6 ms steps unless asked for 1 ms timers (raylib does this for windows it
/// opens; headless servers ask here).
fn finerTimers() void {
    if (comptime @import("builtin").os.tag == .windows) {
        const winmm = struct {
            extern "winmm" fn timeBeginPeriod(period: c_uint) callconv(.winapi) c_uint;
        };
        _ = winmm.timeBeginPeriod(1);
    }
}

/// A server room: its own Lua VM on this thread (net.room_start), ticking at the game's rate
/// until stopped or until its Lua code fails.
fn runRoom(room_id: u32, kind: []const u8, args: []const u8, stop: *std.atomic.Value(bool)) void {
    net.setRoomInbox(room_id);
    jobs.vm_id = room_id;
    // after the VM is gone: results still on their way are freed, not delivered
    defer jobs.forgetVm(room_id);
    engine.tick_dt = if (engine.conf.tick_rate > 0) 1.0 / @as(f64, @floatFromInt(engine.conf.tick_rate)) else 1.0 / 60.0;
    engine.tick = 0;
    engine.time = 0;
    const l = vm.create() catch return;
    defer vm.destroy(l);
    _ = c.lua_getglobal(l, "moon");
    c.lua_createtable(l, 0, 3);
    c.lua_pushinteger(l, room_id);
    c.lua_setfield(l, -2, "id");
    bind.pushStr(l, kind);
    c.lua_setfield(l, -2, "kind");
    bind.pushStr(l, args);
    c.lua_setfield(l, -2, "args");
    c.lua_setfield(l, -2, "_room");
    c.lua_pushinteger(l, 0);
    c.lua_setfield(l, -2, "seed");
    c.lua_pop(l, 1);
    vm.boot(l) catch {
        log.err("room {d} ({s}) failed to boot", .{ room_id, kind });
        return;
    };
    _ = vm.callMoon(l, "_load", &.{}) catch {
        log.err("room {d} ({s}) failed to start", .{ room_id, kind });
        return;
    };
    var pacer: Pacer = .{};
    var crashed = false;
    while (!stop.load(.acquire)) {
        if (!pacer.due()) continue;
        engine.tick += 1;
        engine.time += engine.tick_dt;
        // this room's background results (HTTP...), like the main VM's
        jobs.deliver(l) catch {
            crashed = true;
            break;
        };
        _ = vm.callMoon(l, "_tick", &.{engine.tick_dt}) catch {
            crashed = true;
            break;
        };
        if (engine.quit_requested) break;
    }
    if (crashed) {
        log.err("room {d} ({s}) stopped after an error", .{ room_id, kind });
        // the room's quit handler sees moon._room.crashed and crash_reason (a persistent room keeps
        // its last good save and writes a crash log instead)
        if (c.lua_getglobal(l, "moon") == c.TTABLE) {
            if (c.lua_getfield(l, -1, "_room") == c.TTABLE) {
                c.lua_pushboolean(l, 1);
                c.lua_setfield(l, -2, "crashed");
                bind.pushStr(l, vm.last_error);
                c.lua_setfield(l, -2, "crash_reason");
            }
            c.lua_pop(l, 1);
        }
        c.lua_pop(l, 1);
    }
    // the room saves on the way out (stop, quit, server shutdown, or after an error)
    _ = vm.callMoon(l, "_quit", &.{}) catch {
        log.err("room {d} ({s}): its quit handler failed", .{ room_id, kind });
    };
}

fn shutdown() void {
    if (engine.L) |l| {
        _ = vm.callMoon(l, "_quit", &.{}) catch {};
        vm.destroy(l);
    }
    // rooms first: they stop (and save) while background jobs still run
    net.shutdown();
    jobs.shutdown();
    input.shutdown();
    hooks.shutdown();
    gfx.shutdown();
    font.shutdown();
    if (engine.window_open) rl.closeWindow();
    engine.window_open = false;
}

/// Run every *.lua file in `dir` through the runtime test runner (headless). Returns failures > 0.
pub fn runTests() u8 {
    engine.headless = true;
    const l = vm.create() catch return 1;
    defer {
        vm.destroy(l);
        net.shutdown();
        input.shutdown();
        gfx.shutdown();
        font.shutdown();
        hooks.shutdown();
    }
    engine.vfs.setSaveRoot(saveRootPath()) catch {};
    vm.boot(l) catch return 1;
    _ = c.lua_getglobal(l, "require");
    bind.pushStr(l, "moon.test");
    vm.pcall(l, 1, 1) catch return 1;
    _ = c.lua_getfield(l, -1, "run_dir");
    c.lua_remove(l, -2);
    bind.pushStr(l, ".");
    vm.pcall(l, 1, 1) catch return 1;
    const failures = c.lua_tointegerx(l, -1, null);
    c.lua_pop(l, 1);
    return if (failures > 0) 1 else 0;
}
