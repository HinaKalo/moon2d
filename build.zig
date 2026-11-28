const std = @import("std");
const rlz = @import("raylib_zig");

const lua_sources = [_][]const u8{
    "lapi.c",    "lauxlib.c",  "lbaselib.c", "lcode.c",    "lcorolib.c", "lctype.c",
    "ldblib.c",  "ldebug.c",   "ldo.c",      "ldump.c",    "lfunc.c",    "lgc.c",
    "linit.c",   "liolib.c",   "llex.c",     "lmathlib.c", "lmem.c",     "loadlib.c",
    "lobject.c", "lopcodes.c", "loslib.c",   "lparser.c",  "lstate.c",   "lstring.c",
    "lstrlib.c", "ltable.c",   "ltablib.c",  "ltm.c",      "lundump.c",  "lutf8lib.c",
    "lvm.c",     "lzio.c",
};

pub fn build(b: *std.Build) !void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const is_web = target.result.os.tag == .emscripten;

    const game_dir = b.option([]const u8, "game", "Game directory to bundle (web build / pack)") orelse "examples/hello";

    // ---------------------------------------------------------------- Lua 5.4
    const lua_dep = b.dependency("lua", .{});
    const lua_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    lua_mod.addIncludePath(lua_dep.path("src"));
    // Lua's error handling is setjmp/longjmp; on the web it must be lowered by the emscripten SjLj pass.
    // Determinism: no a*b+c may be contracted into an FMA (the desktop CPU has FMA, wasm does not),
    // and the transcendental functions are renamed to the ones in src/core/detmath.zig (below), so
    // scripts compute the same bits on every target.
    // The rename is a header forced into every Lua file (src/lua/moon_detmath.h): it reads the system
    // <math.h> first, then renames, so libc headers that paste function names into other macros
    // (glibc) stay intact. Plain -Dsin=moon_sin flags broke Linux builds.
    // relative to the build root (the working directory of the compile step)
    const detmath_h = "src/lua/moon_detmath.h";
    const lua_flags: []const []const u8 = if (is_web)
        &.{ "-std=gnu99", "-fno-sanitize=undefined", "-ffp-contract=off", "-include", detmath_h, "-mllvm", "-enable-emscripten-sjlj" }
    else
        &.{ "-std=gnu99", "-fno-sanitize=undefined", "-ffp-contract=off", "-include", detmath_h };
    // Lua seeds its string hash from the clock and from addresses (ASLR), which changes the order of
    // pairs() over string keys from run to run and between targets. A fixed seed makes table
    // iteration reproducible, so replays and lockstep simulations stay in sync.
    lua_mod.addCMacro("luai_makeseed(L)", "0x6d6f6f6eu");
    lua_mod.addCSourceFiles(.{ .root = lua_dep.path("src"), .files = &lua_sources, .flags = lua_flags });
    switch (target.result.os.tag) {
        .windows => {},
        .emscripten => lua_mod.addCMacro("LUA_USE_POSIX", "1"),
        else => lua_mod.addCMacro("LUA_USE_LINUX", "1"),
    }
    const lua_lib = b.addLibrary(.{ .name = "lua", .root_module = lua_mod, .linkage = .static });

    // ---------------------------------------------------------------- SQLite (moon.db; not on the web)
    const sqlite_dep = b.dependency("sqlite", .{});
    const sqlite_mod = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true });
    sqlite_mod.addCSourceFiles(.{
        .root = sqlite_dep.path("."),
        .files = &.{"sqlite3.c"},
        .flags = &.{ "-std=c99", "-fno-sanitize=undefined", "-DSQLITE_THREADSAFE=1", "-DSQLITE_DQS=0", "-DSQLITE_OMIT_LOAD_EXTENSION=1", "-DSQLITE_DEFAULT_FOREIGN_KEYS=1", "-DSQLITE_OMIT_DEPRECATED=1" },
    });
    const sqlite_lib = b.addLibrary(.{ .name = "sqlite3", .root_module = sqlite_mod, .linkage = .static });

    // ---------------------------------------------------------------- raylib
    const raylib_dep = b.dependency("raylib_zig", .{ .target = target, .optimize = optimize });
    const raylib = raylib_dep.module("raylib");
    const raylib_artifact = raylib_dep.artifact("raylib");
    // emcc links the web build without Zig's UBSan runtime: Debug-mode C sanitizer calls in raylib
    // (e.g. ImageFormat, UpdateTextureRec) would be undefined symbols.
    if (is_web) raylib_artifact.root_module.sanitize_c = .off;

    // ---------------------------------------------------------------- engine module
    const build_opts = b.addOptions();
    build_opts.addOption(bool, "web", is_web);
    build_opts.addOption([]const u8, "version", "0.1.0");
    build_opts.addOption(bool, "server", false);

    const engine_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    engine_mod.addImport("raylib", raylib);
    engine_mod.addImport("build_options", build_opts.createModule());
    engine_mod.addIncludePath(lua_dep.path("src"));
    engine_mod.linkLibrary(lua_lib);
    engine_mod.linkLibrary(raylib_artifact);
    if (!is_web) engine_mod.linkLibrary(sqlite_lib);

    if (is_web) {
        try buildWeb(b, engine_mod, raylib_dep, raylib_artifact, lua_lib, optimize, game_dir);
        return;
    }

    // ---------------------------------------------------------------- server build
    // `zig build server [-Dtarget=x86_64-linux-gnu]`: moon2d-server, the same engine without raylib
    // (src/server/raylib_stub.zig answers every raylib call with zeroes). It runs `serve`, headless
    // tools and bots; it never opens a window.
    {
        const server_opts = b.addOptions();
        server_opts.addOption(bool, "web", false);
        server_opts.addOption([]const u8, "version", "0.1.0");
        server_opts.addOption(bool, "server", true);
        const server_mod = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        // raylib-zig's Zig sources only (its module would link the raylib C library)
        const rl_types = b.createModule(.{ .root_source_file = raylib_dep.path("lib/raylib.zig"), .target = target, .optimize = optimize, .link_libc = true });
        const stub_mod = b.createModule(.{ .root_source_file = b.path("src/server/raylib_stub.zig"), .target = target, .optimize = optimize });
        stub_mod.addImport("raylib", rl_types);
        server_mod.addImport("raylib", rl_types);
        server_mod.addImport("raylib_stub", stub_mod);
        server_mod.addImport("build_options", server_opts.createModule());
        server_mod.addIncludePath(lua_dep.path("src"));
        server_mod.linkLibrary(lua_lib);
        server_mod.linkLibrary(sqlite_lib);
        // 1 ms timers on Windows (timeBeginPeriod); raylib links winmm in the normal build
        if (target.result.os.tag == .windows) server_mod.linkSystemLibrary("winmm", .{});
        const server_exe = b.addExecutable(.{ .name = "moon2d-server", .root_module = server_mod });
        const install_server = b.addInstallArtifact(server_exe, .{});
        b.step("server", "Build moon2d-server (no raylib; for hosting `serve` on any OS)").dependOn(&install_server.step);
    }

    const exe = b.addExecutable(.{ .name = "moon2d", .root_module = engine_mod });
    // -Dgui: no console window on Windows (for shipping a packed game; logs then go nowhere)
    if (b.option(bool, "gui", "Build a Windows GUI-subsystem executable (no console window)") orelse false) {
        exe.subsystem = .windows;
    }
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run the engine (pass args after --)").dependOn(&run_cmd.step);

    // ---------------------------------------------------------------- tests
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.addImport("raylib", raylib);
    test_mod.addImport("build_options", build_opts.createModule());
    test_mod.addIncludePath(lua_dep.path("src"));
    test_mod.linkLibrary(lua_lib);
    test_mod.linkLibrary(sqlite_lib);
    test_mod.linkLibrary(raylib_artifact);
    const unit_tests = b.addTest(.{ .root_module = test_mod });
    const run_unit = b.addRunArtifact(unit_tests);

    const lua_tests = b.addRunArtifact(exe);
    lua_tests.addArgs(&.{ "--headless", "--test", "tests/lua" });

    // the same simulation must hash the same on every target (run it under web-smoke too)
    const determinism = b.addRunArtifact(exe);
    determinism.addArgs(&.{ "tests/determinism", "--headless", "--frames", "2" });
    // moon.app end to end: the starter game driven by tests/app_driver
    const app_test = b.addRunArtifact(exe);
    app_test.addArgs(&.{ "examples/starter", "--mount", "tests/app_driver", "--headless", "--frames", "3000", "--save-dir", ".moon-test-save/app" });
    const test_step = b.step("test", "Run Zig unit tests and headless Lua tests");
    test_step.dependOn(&run_unit.step);
    test_step.dependOn(&lua_tests.step);
    test_step.dependOn(&determinism.step);
    test_step.dependOn(&app_test.step);
    // the flagship example end to end: quests, fights, rewards, save/load (tests/lantern_driver)
    const lantern_test = b.addRunArtifact(exe);
    lantern_test.addArgs(&.{ "examples/topdown_rpg", "--mount", "tests/lantern_driver", "--headless", "--frames", "6000", "--save-dir", ".moon-test-save/lantern", "--", "play" });
    test_step.dependOn(&lantern_test.step);
    // ...and its online co-op: two bots fight together in the authoritative server room
    const lantern_coop = b.addRunArtifact(exe);
    lantern_coop.addArgs(&.{ "serve", "examples/topdown_rpg", "--mount", "tests/lantern_coop", "--port", "7795", "--bots", "2", "--bot-frames", "6000", "--save-dir", ".moon-test-save/lantern-server" });
    test_step.dependOn(&lantern_coop.step);
    // large worlds end to end: worldgen, props, terrain, chunk sleeping, saves (tests/survival_driver)
    const survival_test = b.addRunArtifact(exe);
    survival_test.addArgs(&.{ "examples/survival", "--mount", "tests/survival_driver", "--headless", "--frames", "3000", "--save-dir", ".moon-test-save/survival", "--", "play", "size", "120", "seed", "5" });
    test_step.dependOn(&survival_test.step);
    // moon.kit end to end: the rpg template driven by tests/rpg_driver
    const rpg_test = b.addRunArtifact(exe);
    rpg_test.addArgs(&.{ "src/templates/rpg", "--mount", "tests/rpg_driver", "--headless", "--frames", "4000", "--save-dir", ".moon-test-save/rpg", "--", "play" });
    test_step.dependOn(&rpg_test.step);
    // multiplayer over real sockets: a server (lobby + room VM) and two bot clients (tests/net_game)
    const net_test = b.addRunArtifact(exe);
    net_test.addArgs(&.{ "serve", "tests/net_game", "--port", "7791", "--bots", "2", "--bot-frames", "1500", "--net-sim", "60,20,0" });
    test_step.dependOn(&net_test.step);
    // rollback over real sockets: two bots simulate, the room compares their state hashes
    const rollback_test = b.addRunArtifact(exe);
    rollback_test.addArgs(&.{ "serve", "tests/net_rollback", "--port", "7792", "--bots", "2", "--bot-frames", "2400", "--net-sim", "30,15,0" });
    test_step.dependOn(&rollback_test.step);
    // persistent world (tests/net_persist): killed after a save, killed in the middle of one, and a
    // room error; every restart must load the last complete save. The runs share a save folder and
    // go one after another.
    const persist_base = [_][]const u8{ "serve", "tests/net_persist", "--world", "t", "--port", "7795", "--save-dir", ".moon-test-save/persist" };
    const persist_runs = [_]struct { extra: []const []const u8, code: u8 }{
        .{ .extra = &.{ "--new-world", "--test-kill-after-saves", "3" }, .code = 137 },
        .{ .extra = &.{ "--", "check=pending" }, .code = 0 },
        .{ .extra = &.{"--test-kill-mid-save"}, .code = 137 },
        .{ .extra = &.{ "--", "check=done" }, .code = 0 },
        .{ .extra = &.{ "--", "crash" }, .code = 0 },
    };
    var persist_prev: ?*std.Build.Step = null;
    for (persist_runs) |run| {
        const r = b.addRunArtifact(exe);
        r.addArgs(&persist_base);
        r.addArgs(run.extra);
        if (run.code != 0) r.expectExitCode(run.code); // (exit code 0 is the default check)
        r.has_side_effects = true;
        if (persist_prev) |prev| r.step.dependOn(prev);
        persist_prev = &r.step;
    }
    test_step.dependOn(persist_prev.?);
    // examples/arena: its simulation tests, then two bots play a rollback match over real sockets
    const arena_tests = b.addRunArtifact(exe);
    arena_tests.addArgs(&.{ "test", "examples/arena" });
    test_step.dependOn(&arena_tests.step);
    const arena_online = b.addRunArtifact(exe);
    arena_online.addArgs(&.{ "serve", "examples/arena", "--port", "7794", "--bots", "2", "--bot-frames", "4000", "--net-sim", "30,10,0", "--save-dir", ".moon-test-save/arena-server" });
    test_step.dependOn(&arena_online.step);
    // backend services over real HTTP: a bot walks through moon.online (accounts, saves with a
    // conflict, leaderboards, achievements, config, telemetry, custom routes, offline queue, update)
    const online_manifest = b.addRunArtifact(exe);
    online_manifest.addArgs(&.{ "manifest", "tests/online_game/updates", "--version", "2" });
    const online_test = b.addRunArtifact(exe);
    online_test.addArgs(&.{ "serve", "tests/online_game", "--port", "7793", "--bots", "1", "--bot-frames", "3000", "--install-dir", ".moon-test-save/update-test", "--save-dir", ".moon-test-save/online-server" });
    online_test.step.dependOn(&online_manifest.step);
    test_step.dependOn(&online_test.step);
    // moon2d check / moon2d test on the rpg template (its tests/ and tests/replays/)
    const check_rpg = b.addRunArtifact(exe);
    check_rpg.addArgs(&.{ "check", "src/templates/rpg" });
    test_step.dependOn(&check_rpg.step);
    const test_rpg = b.addRunArtifact(exe);
    test_rpg.addArgs(&.{ "test", "src/templates/rpg" });
    test_step.dependOn(&test_rpg.step);
    // the `moon2d new` templates are runnable games themselves
    // (each starts in its first gameplay scene)
    const tpl_runs = [_][2][]const u8{
        .{ "blank", "play" },  .{ "platformer", "play" }, .{ "rpg", "play" },          .{ "topdown", "play" },
        .{ "action", "play" }, .{ "shmup", "play" },      .{ "td", "play" },           .{ "turn_battle", "battle" },
        .{ "vn", "story" },    .{ "arena-online", "lobby" },
    };
    for (tpl_runs) |tpl| {
        const run_tpl = b.addRunArtifact(exe);
        run_tpl.addArgs(&.{ b.fmt("src/templates/{s}", .{tpl[0]}), "--headless", "--frames", "300", "--save-dir", ".moon-test-save/templates", "--", tpl[1] });
        test_step.dependOn(&run_tpl.step);
    }
    const tpl_arena_tests = b.addRunArtifact(exe);
    tpl_arena_tests.addArgs(&.{ "test", "src/templates/arena-online" });
    test_step.dependOn(&tpl_arena_tests.step);

    // ---------------------------------------------------------------- tooling
    const types_cmd = b.addRunArtifact(exe);
    types_cmd.addArgs(&.{ "--gen-types", "docs" });
    b.step("docs", "Generate docs/moon.d.lua and docs/API.md").dependOn(&types_cmd.step);
    // large-world budgets: 400x400 cells, 50k props, 3k creatures (use -Doptimize=ReleaseFast)
    const bench_cmd = b.addRunArtifact(exe);
    bench_cmd.addArgs(&.{ "tests/bench_world", "--headless", "--frames", "5", "--", "strict" });
    b.step("bench", "Large-world benchmark with budgets (tests/bench_world; best with -Doptimize=ReleaseFast)").dependOn(&bench_cmd.step);

    const pack_name = b.option([]const u8, "pack-name", "File name of the packed executable (default game.exe)") orelse "game.exe";
    const pack_cmd = b.addRunArtifact(exe);
    pack_cmd.addArgs(&.{ "--pack", game_dir });
    const packed_exe = pack_cmd.addOutputFileArg("game.exe");
    pack_cmd.expectExitCode(0); // the tool logs progress to stderr; only the exit code matters
    const install_packed = b.addInstallBinFile(packed_exe, pack_name);
    b.step("pack", "Fuse -Dgame=<dir> into a standalone zig-out/bin/game.exe").dependOn(&install_packed.step);

    // release: zig-out/release/<game>/ with bin/<game>.exe (packed, no console, ReleaseFast) and
    // web/<game>/ (ReleaseSmall; -Drelease-web=false skips it when the Emscripten SDK is missing)
    const game_name = std.fs.path.basename(game_dir);
    const out_dir = b.fmt("zig-out/release/{s}", .{game_name});
    const rel_win = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "pack", b.fmt("-Dgame={s}", .{game_dir}), "-Dgui=true", "-Doptimize=ReleaseFast", b.fmt("-Dpack-name={s}.exe", .{game_name}), "-p", out_dir });
    const release_step = b.step("release", "Build -Dgame=<dir> for shipping: zig-out/release/<game>/{bin,web,server}");
    // bin/manifest.json: what moon.online's updater compares against (host bin/ under /updates/)
    const release_version = b.option([]const u8, "release-version", "Version written to the update manifest (default 1)") orelse "1";
    const rel_manifest = b.addRunArtifact(exe);
    rel_manifest.addArgs(&.{ "manifest", b.fmt("{s}/bin", .{out_dir}), "--version", release_version });
    rel_manifest.step.dependOn(&rel_win.step);
    release_step.dependOn(&rel_manifest.step);
    // server/: moon2d-server for this machine (cross-compile with zig build server -Dtarget=...)
    const rel_server = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "server", "-Doptimize=ReleaseSafe", "-p", b.fmt("{s}/server", .{out_dir}) });
    release_step.dependOn(&rel_server.step);
    if (b.option(bool, "release-web", "Include the web bundle in `release` (default true)") orelse true) {
        const rel_web = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "web", "-Dtarget=wasm32-emscripten", b.fmt("-Dgame={s}", .{game_dir}), "-Doptimize=ReleaseSmall", "-p", out_dir });
        rel_web.step.dependOn(&rel_win.step);
        release_step.dependOn(&rel_web.step);
    }
}

fn buildWeb(
    b: *std.Build,
    engine_mod: *std.Build.Module,
    raylib_dep: *std.Build.Dependency,
    raylib_artifact: *std.Build.Step.Compile,
    lua_lib: *std.Build.Step.Compile,
    optimize: std.builtin.OptimizeMode,
    game_dir: []const u8,
) !void {
    const emsdk = rlz.emsdk;
    // raylib's build always attaches an "Activate EMSDK" step (takeown + `emsdk install 4.0.19`), which
    // fails without admin rights and asks for a version the pinned emsdk (4.0.9) does not know.
    // The SDK is installed once with `python emsdk.py install 4.0.9 && python emsdk.py activate 4.0.9`
    // inside zig-pkg/<emsdk>, so drop that step.
    {
        const deps = &raylib_artifact.step.dependencies;
        var i: usize = 0;
        while (i < deps.items.len) {
            if (std.mem.eql(u8, deps.items[i].name, "Activate EMSDK")) _ = deps.orderedRemove(i) else i += 1;
        }
    }
    // Lua (and our code) need the emscripten sysroot headers.
    lua_lib.root_module.addIncludePath(try emsdk.path(b, "upstream/emscripten/cache/sysroot/include"));
    const wasm = b.addLibrary(.{ .name = "moon2d", .root_module = engine_mod });

    var flags = emsdk.emccDefaultFlags(b.allocator, .{ .optimize = optimize, .asyncify = false, .fsanitize = false });
    try flags.put("-sSUPPORT_LONGJMP=emscripten", {});
    try flags.put("-lidbfs.js", {});
    var settings = emsdk.emccDefaultSettings(b.allocator, .{
        .optimize = optimize,
        .memory_growth = true,
        .total_memory = 64 * 1024 * 1024,
    });
    try settings.put("EXPORTED_RUNTIME_METHODS", "['ccall','FS','IDBFS']");
    // called from src/web/moon_lib.js
    try settings.put("EXPORTED_FUNCTIONS", "['_main','_malloc','_free','_moon_http_done','_moon_net_event']");
    try settings.put("STACK_SIZE", "1048576");
    // Debug Zig code calls @returnAddress() (allocator bookkeeping), which emscripten only supports
    // with the offset converter.
    if (optimize == .debug) try settings.put("USE_OFFSET_CONVERTER", "1");

    const emcc_step = try emsdk.emccStep(b, &.{}, &.{ raylib_artifact, lua_lib, wasm }, .{
        .optimize = optimize,
        .flags = flags,
        .settings = settings,
        .shell_file_path = b.path("src/web/shell.html"),
        .js_library_path = b.path("src/web/moon_lib.js"),
        // one folder per game: zig-out/web/<game_dir basename>/index.html
        .install_dir = .{ .custom = b.fmt("web/{s}", .{std.fs.path.basename(game_dir)}) },
        .preload_paths = &.{.{ .src_path = b.path(game_dir), .virtual_path = "/game" }},
        .out_file_name = "index.html",
    });
    for (emcc_step.dependencies.items) |dep| {
        const run = dep.cast(std.Build.Step.Run) orelse continue;
        // emcc.py can't be spawned directly on Windows; use emcc.bat (same fix as raylib-zig).
        if (@import("builtin").os.tag == .windows) {
            run.argv.items[0].lazy_path.lazy_path = try emsdk.path(b, "upstream/emscripten/emcc.bat");
        }
        // The game folder is passed to --preload-file as a plain path, so the build cache does not
        // see edits to the game's files: always re-run the link step.
        run.has_side_effects = true;
        break;
    }
    _ = raylib_dep;
    b.getInstallStep().dependOn(emcc_step);

    // web-check: Lua error handling (setjmp/longjmp) inside wasm, run under emsdk's Node.
    const check_mod = b.createModule(.{
        .root_source_file = b.path("src/webcheck.zig"),
        .target = engine_mod.resolved_target,
        .optimize = optimize,
        .link_libc = true,
    });
    check_mod.linkLibrary(lua_lib);
    const check_lib = b.addLibrary(.{ .name = "webcheck", .root_module = check_mod });
    var check_flags = emsdk.EmccFlags.init(b.allocator);
    try check_flags.put("-sSUPPORT_LONGJMP=emscripten", {});
    try check_flags.put("-sENVIRONMENT=node", {});
    var check_settings = emsdk.EmccSettings.init(b.allocator);
    try check_settings.put("ALLOW_MEMORY_GROWTH", "1");
    const check_emcc = try emsdk.emccStep(b, &.{}, &.{ lua_lib, check_lib }, .{
        .optimize = optimize,
        .flags = check_flags,
        .settings = check_settings,
        .install_dir = .{ .custom = "webcheck" },
        .out_file_name = "webcheck.js",
    });
    if (@import("builtin").os.tag == .windows) {
        for (check_emcc.dependencies.items) |dep| {
            const run = dep.cast(std.Build.Step.Run) orelse continue;
            run.argv.items[0].lazy_path.lazy_path = try emsdk.path(b, "upstream/emscripten/emcc.bat");
            break;
        }
    }
    const node_exe = try emsdk.path(b, if (@import("builtin").os.tag == .windows) "node/20.18.0_64bit/bin/node.exe" else "node/20.18.0_64bit/bin/node");
    const node = b.addRunFile(node_exe);
    node.addFileArg(b.graph.path(.install_prefix, "webcheck/webcheck.js"));
    node.step.dependOn(check_emcc);
    b.step("web-check", "Verify Lua error handling under wasm (needs -Dtarget=wasm32-emscripten)").dependOn(&node.step);
    b.step("web", "Build the web bundle into zig-out/web/<game>").dependOn(emcc_step);

    // web-smoke: run the bundled game headless under Node for N frames; any engine [error] fails.
    const frames = b.option(u32, "frames", "Frames for web-smoke (default 300)") orelse 300;
    const game_args = b.option([]const u8, "args", "Space-separated game arguments for web-smoke") orelse "";
    const smoke = b.addRunFile(node_exe);
    smoke.addArgs(&.{
        "-e",
        b.fmt(
            \\globalThis.moonHeadless = 1; globalThis.moonFrames = {d}; globalThis.moonArgs = "{s}";
            \\const fail = (...a) => {{ const s = a.join(" "); if (s.includes("[error]") || s.includes("Aborted")) process.exitCode = 1; }};
            \\for (const k of ["error", "warn", "log"]) {{ const o = console[k]; console[k] = (...a) => {{ fail(...a); o(...a); }}; }}
            \\process.on("uncaughtException", (e) => {{ console.error(e); process.exitCode = 1; }});
            \\require(process.cwd() + "/index.js");
        , .{ frames, game_args }),
    });
    smoke.setCwd(b.graph.path(.install_prefix, b.fmt("web/{s}", .{std.fs.path.basename(game_dir)})));
    smoke.step.dependOn(emcc_step);
    b.step("web-smoke", "Run -Dgame headless as wasm under Node (-Dframes, -Dargs)").dependOn(&smoke.step);
}
