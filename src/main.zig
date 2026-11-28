//! moon2d — a pure-code 2D game runtime: raylib for the platform, Lua 5.4 for the game.
//!
//!   moon2d [game_dir|game.pak] [options] [-- game args...]
//!   moon2d new <dir> [template]               create a game (templates: blank, platformer, rpg)
//!   moon2d gen <kind> <name> [--game dir]     add a scene/entity/system/ui/data/level file
//!   moon2d assets search <words> | add <id>   the moon asset library (assets.moonl.cloud)
//!   moon2d check <game>                       check data, prefabs, scenes, levels, assets, locales
//!   moon2d locale <game> export|import [csv]  translations as one CSV file
//!   moon2d test <game>                        the game's tests/*.lua and tests/replays/*.rec
//!   moon2d serve <game> [--port 7777]         the game's server: WebSocket peers, rooms, HTTP
//!       [--world NAME [--new-world] [--seed N]]  one persistent world room, saved under worlds/NAME/
//!   moon2d admin <url> <command> [--token T]  a running server's admin routes (stats, users, ban...)
//!   moon2d manifest <dir> [--version v]       manifest.json (sha256 of every file) for updates
//!         [--bots N [--bot-frames F]]         ... plus N headless bot clients; exits when they do
//!   --net-sim 120ms,20ms,2%                   simulate latency, jitter and loss on every connection
//!   --realtime                                headless runs keep wall-clock pace (network bots)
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
//!   --save-dir dir          keep saves and settings in dir (tests; default: the user's data folder)
const std = @import("std");
const engine = @import("core/engine.zig");
const log = @import("core/log.zig");
const app = @import("core/app.zig");
const vfs_mod = @import("core/vfs.zig");
const docs = @import("tools/docs.zig");
const scaffold = @import("tools/scaffold.zig");
const assets_cli = @import("tools/assets_cli.zig");
const admin_cli = @import("tools/admin_cli.zig");
const update_mod = @import("modules/update.zig");
const web = @import("core/web.zig");
const build_options = @import("build_options");

// moon2d-server (zig build server) links no raylib: the generated stubs stand in for it.
comptime {
    if (build_options.server) _ = @import("raylib_stub");
}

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

    // subcommands: moon2d new <dir> [template] / moon2d gen <kind> <name> [--game dir]
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "new")) {
        if (argv.len < 3) {
            log.err("usage: moon2d new <dir> [template]", .{});
            for (scaffold.templates) |t| log.info("  {s: <12} {s}", .{ t.name, t.about });
            return 1;
        }
        return scaffold.newGame(argv[2], if (argv.len >= 4) argv[3] else null);
    }
    if (argv.len >= 3 and std.mem.eql(u8, argv[1], "assets")) {
        const rest: []const []const u8 = @ptrCast(argv[3..]);
        if (std.mem.eql(u8, argv[2], "search")) return assets_cli.search(rest);
        if (std.mem.eql(u8, argv[2], "add")) return assets_cli.add(rest);
        log.err("usage: moon2d assets search <words...> | moon2d assets add <id...> [--game dir]", .{});
        return 1;
    }
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "admin")) {
        return admin_cli.run(@ptrCast(argv[2..]));
    }
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "manifest")) {
        if (argv.len < 3) {
            log.err("usage: moon2d manifest <dir> [--version v]", .{});
            return 1;
        }
        const version: []const u8 = if (argv.len >= 5 and std.mem.eql(u8, argv[3], "--version")) argv[4] else "0";
        return update_mod.writeManifest(argv[2], version);
    }
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "gen")) {
        if (argv.len < 4) {
            log.err("usage: moon2d gen <scene|entity|system|ui|data|level|room|route> <name> [--game dir]", .{});
            return 1;
        }
        const game_dir: []const u8 = if (argv.len >= 6 and std.mem.eql(u8, argv[4], "--game")) argv[5] else ".";
        return scaffold.gen(argv[2], argv[3], game_dir);
    }

    var opts: engine.RunOptions = .{};
    var game_path: ?[]const u8 = null;
    var extra: std.ArrayList([]const u8) = .empty;
    var mounts: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    // tools that run inside a game: moon2d check <game> / moon2d locale <game> export|import
    if (argv.len >= 2 and (std.mem.eql(u8, argv[1], "check") or std.mem.eql(u8, argv[1], "locale"))) {
        opts.tool = argv[1];
        opts.headless = true;
        i = 2;
    }
    // moon2d serve <game> [--port N]: the game's server (server/main.lua, server/rooms/*.lua)
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "serve")) {
        opts.serve = true;
        opts.headless = true;
        i = 2;
    }
    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "test")) {
        if (argv.len < 3) {
            log.err("usage: moon2d test <game>", .{});
            return 1;
        }
        return testGame(argv[2]);
    }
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
        } else if (std.mem.eql(u8, a, "--realtime")) {
            opts.realtime = true;
        } else if (std.mem.eql(u8, a, "--install-dir")) {
            opts.install_dir = next(argv, &i, a) orelse return 1;
        } else if (std.mem.eql(u8, a, "--net-sim")) {
            const v = next(argv, &i, a) orelse return 1;
            var vals: [3]f64 = .{ 0, 0, 0 };
            var it = std.mem.splitScalar(u8, v, ',');
            var k: usize = 0;
            while (it.next()) |part| : (k += 1) {
                if (k >= 3) break;
                const trimmed = std.mem.trim(u8, part, " ms%");
                vals[k] = std.fmt.parseFloat(f64, trimmed) catch {
                    log.err("--net-sim expects latency,jitter,loss (e.g. 120ms,20ms,2%)", .{});
                    return 1;
                };
            }
            opts.net_sim = vals;
        } else if (std.mem.eql(u8, a, "--bots")) {
            const v = next(argv, &i, a) orelse return 1;
            opts.bots = std.fmt.parseInt(u32, v, 10) catch {
                log.err("--bots expects a number", .{});
                return 1;
            };
        } else if (std.mem.eql(u8, a, "--bot-frames")) {
            const v = next(argv, &i, a) orelse return 1;
            opts.bot_frames = std.fmt.parseInt(u64, v, 10) catch {
                log.err("--bot-frames expects a number", .{});
                return 1;
            };
        } else if (std.mem.eql(u8, a, "--port")) {
            const v = next(argv, &i, a) orelse return 1;
            opts.port = std.fmt.parseInt(u16, v, 10) catch {
                log.err("--port expects a number", .{});
                return 1;
            };
        } else if (std.mem.eql(u8, a, "--world")) {
            opts.world = next(argv, &i, a) orelse return 1;
        } else if (std.mem.eql(u8, a, "--new-world")) {
            opts.new_world = true;
        } else if (std.mem.eql(u8, a, "--seed")) {
            const v = next(argv, &i, a) orelse return 1;
            opts.world_seed = std.fmt.parseInt(i64, v, 10) catch {
                log.err("--seed expects a number", .{});
                return 1;
            };
        } else if (std.mem.eql(u8, a, "--test-kill-after-saves")) {
            const v = next(argv, &i, a) orelse return 1;
            opts.test_kill_after_saves = std.fmt.parseInt(u32, v, 10) catch {
                log.err("--test-kill-after-saves expects a number", .{});
                return 1;
            };
        } else if (std.mem.eql(u8, a, "--test-kill-mid-save")) {
            opts.test_kill_mid_save = true;
        } else if (std.mem.eql(u8, a, "--tool")) {
            opts.tool = next(argv, &i, a) orelse return 1;
            opts.headless = true;
        } else if (std.mem.eql(u8, a, "--save-dir")) {
            opts.save_dir = next(argv, &i, a) orelse return 1;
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
            log.info("usage: moon2d [game_dir|game.pak] [--headless] [--frames N] [--screenshot out.png] [--record f] [--replay f] [--test dir] [--mount dir] [--save-dir dir] [--pack dir out.exe] [--gen-types dir] [-- args]", .{});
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
    opts.mounts = mounts.items;
    engine.run_opts.mounts = mounts.items;
    for (mounts.items) |dir| {
        engine.vfs.mountDir(dir) catch |e| {
            log.err("cannot mount '{s}': {s}", .{ dir, @errorName(e) });
            return 1;
        };
    }
    engine.run_opts = opts;
    // a game is main.lua, or folders run by moon.app (conf.lua, scenes/...)
    if (!engine.vfs.exists("main.lua") and !engine.vfs.exists("conf.lua") and !engine.vfs.exists("scenes")) {
        log.err("no game in '{s}' (expected main.lua, or conf.lua and scenes/)", .{opts.game_path});
        return 1;
    }
    return app.run();
}

/// moon2d test <game>: the game's tests/*.lua (moon.test, with the game's files available), then
/// every tests/replays/*.rec replayed headless (a divergence fails). Each runs in a child process.
fn testGame(game: []const u8) u8 {
    const io = engine.io;
    const a = engine.gpa;
    const self_exe = std.process.executablePathAlloc(io, a) catch return 1;
    defer a.free(self_exe);
    const save = ".moon-test-save/game-tests";
    var failed: u32 = 0;
    var runs: u32 = 0;
    const cwd = std.Io.Dir.cwd();
    const tests_dir = std.fmt.allocPrint(a, "{s}/tests", .{game}) catch return 1;
    defer a.free(tests_dir);
    if (cwd.openDir(io, tests_dir, .{})) |d| {
        var dd = d;
        dd.close(io);
        runs += 1;
        if (!runChild(&.{ self_exe, game, "--tool", "test", "--save-dir", save })) failed += 1;
    } else |_| log.info("no {s}", .{tests_dir});
    const rec_dir = std.fmt.allocPrint(a, "{s}/tests/replays", .{game}) catch return 1;
    defer a.free(rec_dir);
    if (cwd.openDir(io, rec_dir, .{ .iterate = true })) |d| {
        var dd = d;
        defer dd.close(io);
        var it = dd.iterate();
        while (it.next(io) catch null) |e| {
            if (e.kind != .file or !std.mem.endsWith(u8, e.name, ".rec")) continue;
            const rec = std.fmt.allocPrint(a, "{s}/{s}", .{ rec_dir, e.name }) catch continue;
            defer a.free(rec);
            log.info("-- replay {s}", .{e.name});
            runs += 1;
            if (!runChild(&.{ self_exe, game, "--headless", "--replay", rec, "--save-dir", save })) failed += 1;
        }
    } else |_| {}
    if (failed > 0) {
        log.err("test: {d} of {d} run(s) failed", .{ failed, runs });
        return 1;
    }
    log.info("test: {d} run(s) passed", .{runs});
    return 0;
}

fn runChild(argv: []const []const u8) bool {
    var child = std.process.spawn(engine.io, .{ .argv = argv }) catch |e| {
        log.err("cannot start {s}: {s}", .{ argv[0], @errorName(e) });
        return false;
    };
    const term = child.wait(engine.io) catch return false;
    return term.success();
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
