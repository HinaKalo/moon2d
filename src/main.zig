//! moon2d — a pure-code 2D game runtime: raylib for the platform, Lua 5.4 for the game.
//!
//!   moon2d [game_dir|game.pak] [options] [-- game args...]
//!
//!   --headless              no window/audio (scripts, CI)
//!   --frames N              run N frames then quit (deterministic timing)
//!   --screenshot out.png    save the last frame (with --frames)
//!   --record file.rec       record input actions to a file
//!   --replay file.rec       replay a recording (exit code 2 if the state hash diverges)
//!   --test dir              run Lua tests in dir headless (exit code 1 on failure)
//!   --pack game_dir out.exe fuse a game directory into a standalone executable
//!   --gen-types out_dir     write moon.d.lua (LuaLS annotations) and API.md
//!   --mount dir             mount another directory over the game (mods, shared assets); repeatable
const std = @import("std");
const engine = @import("core/engine.zig");
const log = @import("core/log.zig");
const app = @import("core/app.zig");
const vfs_mod = @import("core/vfs.zig");
const docs = @import("tools/docs.zig");
const web = @import("core/web.zig");

comptime {
    _ = @import("core/detmath.zig"); // moon_sin, moon_pow, ... for the Lua sources
}

pub fn main(init: std.process.Init) u8 {
    engine.init(init.gpa, init.io);
    defer engine.arena_state.deinit();
    engine.env = init.environ_map;
    engine.vfs = vfs_mod.Vfs.init(engine.gpa, engine.io);
    defer engine.vfs.deinit();

    if (engine.is_web) {
        engine.vfs.mountDir("/game") catch |e| {
            log.err("cannot mount /game: {s}", .{@errorName(e)});
            return 1;
        };
        engine.run_opts.headless = web.headlessRequested();
        engine.run_opts.frames = web.framesRequested();
        engine.run_opts.args = web.argsRequested(engine.arena);
        return app.run();
    }

    const argv = init.minimal.args.toSlice(engine.arena) catch return 1;
    var opts: engine.RunOptions = .{};
    var game_path: ?[]const u8 = null;
    var extra: std.ArrayList([]const u8) = .empty;
    var mounts: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const a: []const u8 = argv[i];
        const next = struct {
            fn get(list: []const [:0]const u8, idx: *usize, flag: []const u8) ?[]const u8 {
                if (idx.* + 1 >= list.len) {
                    log.err("{s} needs a value", .{flag});
                    return null;
                }
                idx.* += 1;
                return list[idx.*];
            }
        }.get;
        if (std.mem.eql(u8, a, "--")) {
            i += 1;
            while (i < argv.len) : (i += 1) extra.append(engine.arena, argv[i]) catch {};
            break;
        } else if (std.mem.eql(u8, a, "--headless")) {
            opts.headless = true;
        } else if (std.mem.eql(u8, a, "--frames")) {
            const v = next(argv, &i, a) orelse return 1;
            opts.frames = std.fmt.parseInt(u64, v, 10) catch {
                log.err("--frames expects a number", .{});
                return 1;
            };
        } else if (std.mem.eql(u8, a, "--screenshot")) {
            opts.screenshot = next(argv, &i, a) orelse return 1;
        } else if (std.mem.eql(u8, a, "--record")) {
            opts.record = next(argv, &i, a) orelse return 1;
        } else if (std.mem.eql(u8, a, "--replay")) {
            opts.replay = next(argv, &i, a) orelse return 1;
        } else if (std.mem.eql(u8, a, "--test")) {
            opts.test_dir = next(argv, &i, a) orelse return 1;
        } else if (std.mem.eql(u8, a, "--mount")) {
            const dir = next(argv, &i, a) orelse return 1;
            mounts.append(engine.arena, dir) catch return 1;
        } else if (std.mem.eql(u8, a, "--pack")) {
            const dir = next(argv, &i, a) orelse return 1;
            const out = next(argv, &i, a) orelse return 1;
            return pack(dir, out);
        } else if (std.mem.eql(u8, a, "--gen-types")) {
            const out = next(argv, &i, a) orelse return 1;
            docs.generate(out) catch |e| {
                log.err("gen-types failed: {s}", .{@errorName(e)});
                return 1;
            };
            return 0;
        } else if (std.mem.eql(u8, a, "--version")) {
            log.info("moon2d {s}", .{engine.version});
            return 0;
        } else if (std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h")) {
            log.info("usage: moon2d [game_dir|game.pak] [--headless] [--frames N] [--screenshot out.png] [--record f] [--replay f] [--test dir] [--mount dir] [--pack dir out.exe] [--gen-types dir] [-- args]", .{});
            return 0;
        } else if (a.len > 0 and a[0] == '-') {
            log.err("unknown option {s}", .{a});
            return 1;
        } else if (game_path == null) {
            game_path = a;
        } else {
            extra.append(engine.arena, a) catch {};
        }
    }
    opts.args = extra.items;

    if (opts.test_dir) |dir| {
        engine.run_opts = opts;
        engine.vfs.mountDir(dir) catch |e| {
            log.err("cannot open test dir {s}: {s}", .{ dir, @errorName(e) });
            return 1;
        };
        return app.runTests();
    }

    // Game source: fused pak > explicit path > current directory
    if (game_path == null and engine.vfs.mountFused()) {
        game_path = "<fused>";
    } else {
        const p = game_path orelse ".";
        game_path = p;
        if (std.mem.endsWith(u8, p, ".pak")) {
            engine.vfs.mountPakFile(p) catch |e| {
                log.err("cannot open pak {s}: {s}", .{ p, @errorName(e) });
                return 1;
            };
        } else {
            engine.vfs.mountDir(p) catch |e| {
                log.err("cannot open game directory '{s}': {s}", .{ p, @errorName(e) });
                return 1;
            };
        }
    }
    opts.game_path = game_path.?;
    for (mounts.items) |dir| {
        engine.vfs.mountDir(dir) catch |e| {
            log.err("cannot mount '{s}': {s}", .{ dir, @errorName(e) });
            return 1;
        };
    }
    engine.run_opts = opts;
    if (!engine.vfs.exists("main.lua")) {
        log.err("no main.lua in '{s}'", .{opts.game_path});
        return 1;
    }
    return app.run();
}

fn pack(dir: []const u8, out: []const u8) u8 {
    const exe = std.process.executablePathAlloc(engine.io, engine.gpa) catch return 1;
    defer engine.gpa.free(exe);
    vfs_mod.fuse(engine.gpa, engine.io, exe, dir, out) catch |e| {
        log.err("pack failed: {s}", .{@errorName(e)});
        return 1;
    };
    // success goes to stdout (zig build treats stderr from a checked step as a failure report)
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "packed {s} -> {s}\n", .{ dir, out }) catch return 0;
    std.Io.File.stdout().writeStreamingAll(engine.io, msg) catch {};
    return 0;
}
