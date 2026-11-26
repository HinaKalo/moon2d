//! Emscripten glue (only referenced when building for the web).
const std = @import("std");
const engine = @import("engine.zig");

extern fn emscripten_set_main_loop(func: *const fn () callconv(.c) void, fps: c_int, simulate_infinite_loop: c_int) void;
extern fn emscripten_cancel_main_loop() void;
extern fn emscripten_run_script(script: [*:0]const u8) void;
extern fn emscripten_run_script_int(script: [*:0]const u8) c_int;

pub fn setMainLoop(f: *const fn () callconv(.c) void) void {
    if (!engine.is_web) return;
    emscripten_set_main_loop(f, 0, 1);
}

pub fn cancelMainLoop() void {
    if (!engine.is_web) return;
    emscripten_cancel_main_loop();
}

/// Mount an IndexedDB-backed directory at /save and start loading it.
pub fn mountSaveFs() void {
    if (!engine.is_web) return;
    emscripten_run_script(
        \\(function(){
        \\  try { FS.mkdir('/save'); } catch (e) {}
        \\  if (typeof indexedDB === 'undefined') {
        \\    console.warn('moon2d: IndexedDB unavailable, saves will not persist');
        \\    Module.moonSaveReady = -1;
        \\    return;
        \\  }
        \\  try {
        \\    FS.mount(IDBFS, {}, '/save');
        \\    Module.moonSaveReady = 0;
        \\    FS.syncfs(true, function (err) { Module.moonSaveReady = err ? -1 : 1; });
        \\  } catch (e) {
        \\    console.warn('moon2d: IndexedDB unavailable, saves will not persist', e);
        \\    Module.moonSaveReady = -1;
        \\  }
        \\})();
    );
}

/// 0 = still loading, 1 = ready, -1 = failed (saves will not persist).
pub fn saveFsState() c_int {
    if (!engine.is_web) return 1;
    return emscripten_run_script_int("Module.moonSaveReady|0");
}

extern fn emscripten_force_exit(status: c_int) void;

/// `Module.moonHeadless = 1` (or `globalThis.moonHeadless` under Node) runs without a window.
pub fn headlessRequested() bool {
    if (!engine.is_web) return false;
    return emscripten_run_script_int("((typeof Module!=='undefined'&&Module.moonHeadless)||globalThis.moonHeadless)|0") != 0;
}

/// `Module.moonFrames = N` quits after N frames (0 = run forever).
pub fn framesRequested() ?u64 {
    if (!engine.is_web) return null;
    const n = emscripten_run_script_int("((typeof Module!=='undefined'&&Module.moonFrames)||globalThis.moonFrames)|0");
    return if (n > 0) @intCast(n) else null;
}

extern fn emscripten_run_script_string(script: [*:0]const u8) [*:0]const u8;

/// `Module.moonArgs = "a b c"` becomes moon.load(args) / moon.sys.args().
pub fn argsRequested(alloc: std.mem.Allocator) []const []const u8 {
    if (!engine.is_web) return &.{};
    const s = std.mem.span(emscripten_run_script_string("String((typeof Module!=='undefined'&&Module.moonArgs)||globalThis.moonArgs||'')"));
    var list: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, s, ' ');
    while (it.next()) |a| list.append(alloc, alloc.dupe(u8, a) catch continue) catch {};
    return list.items;
}

pub fn exit(code: u8) void {
    if (!engine.is_web) return;
    emscripten_force_exit(code);
}

/// Flush /save to IndexedDB (call after writing a save).
pub fn syncSaves() void {
    if (!engine.is_web) return;
    emscripten_run_script("FS.syncfs(false, function(){});");
}
