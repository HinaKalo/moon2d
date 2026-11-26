//! Lua VM lifecycle: state creation, module loading through the VFS, protected calls with traceback.
const std = @import("std");
const util = @import("../core/util.zig");
const c = @import("c.zig");
const bind = @import("bind.zig");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const runtime = @import("../runtime/index.zig");
const modules = @import("../modules/index.zig");
const detmath = @import("../core/detmath.zig");

pub const L = *c.State;

/// Last error message (with traceback) of a failed protected call.
threadlocal var err_storage: [8192]u8 = undefined;
pub threadlocal var last_error: []const u8 = "";

fn setError(msg: []const u8) void {
    const n = @min(msg.len, err_storage.len);
    @memcpy(err_storage[0..n], msg[0..n]);
    last_error = err_storage[0..n];
}

// ---------------------------------------------------------------- traceback handler
fn msgHandler(ls: ?*c.State) callconv(.c) c_int {
    const l = ls.?;
    var msg: [*:0]const u8 = "(error object is not a string)";
    if (c.lua_type(l, 1) == c.TSTRING) {
        msg = @ptrCast(c.lua_tolstring(l, 1, null).?);
    } else if (c.luaL_callmeta(l, 1, "__tostring") != 0 and c.lua_type(l, -1) == c.TSTRING) {
        return 1;
    } else if (c.lua_type(l, 1) == c.TTABLE) {
        // structured error {message=...}
        _ = c.lua_getfield(l, 1, "message");
        if (c.lua_type(l, -1) == c.TSTRING) msg = @ptrCast(c.lua_tolstring(l, -1, null).?);
    }
    c.luaL_traceback(l, l, msg, 1);
    return 1;
}

/// Call the function below `nargs` arguments in protected mode. On failure the error (with traceback)
/// is logged, stored in `last_error`, and error.LuaError is returned. The stack is left balanced
/// (results pushed on success).
pub fn pcall(l: L, nargs: c_int, nresults: c_int) error{LuaError}!void {
    const base = c.lua_gettop(l) - nargs;
    c.lua_pushcfunction(l, msgHandler);
    c.lua_insert(l, base);
    const status = c.lua_pcall(l, nargs, nresults, base);
    c.lua_remove(l, base);
    if (status != c.OK) {
        const msg = bind.toStr(l, -1) orelse "(unknown error)";
        setError(msg);
        log.err("{s}", .{msg});
        c.lua_pop(l, 1);
        return error.LuaError;
    }
}

/// Load a chunk from memory; pushes the function on success.
pub fn load(l: L, data: []const u8, chunkname: []const u8) error{LuaError}!void {
    var name_buf: [600]u8 = undefined;
    const name = util.bufPrintZ(&name_buf, "@{s}", .{chunkname}) catch "@?";
    if (c.luaL_loadbufferx(l, data.ptr, data.len, name.ptr, "t") != c.OK) {
        const msg = bind.toStr(l, -1) orelse "(load error)";
        setError(msg);
        log.err("{s}", .{msg});
        c.lua_pop(l, 1);
        return error.LuaError;
    }
}

/// Run a file from the VFS. Results are discarded.
pub fn runFile(l: L, path: []const u8) error{ LuaError, NotFound }!void {
    const data = engine.vfs.read(path) catch {
        var buf: [600]u8 = undefined;
        setError(std.fmt.bufPrint(&buf, "cannot open '{s}'", .{path}) catch "cannot open file");
        return error.NotFound;
    };
    defer engine.gpa.free(data);
    try load(l, data, path);
    try pcall(l, 0, 0);
}

/// Run a file from the VFS, leaving its first result on the stack.
pub fn runFileResult(l: L, path: []const u8) error{ LuaError, NotFound }!void {
    const data = engine.vfs.read(path) catch return error.NotFound;
    defer engine.gpa.free(data);
    try load(l, data, path);
    try pcall(l, 0, 1);
}

/// Look up `moon.<name>`; if it is a function, call it with the given number args. Returns false when
/// the callback is not defined.
pub fn callMoon(l: L, name: [:0]const u8, args: []const f64) error{LuaError}!bool {
    if (c.lua_getglobal(l, "moon") != c.TTABLE) {
        c.lua_pop(l, 1);
        return false;
    }
    const t = c.lua_getfield(l, -1, name.ptr);
    c.lua_remove(l, -2);
    if (t != c.TFUNCTION) {
        c.lua_pop(l, 1);
        return false;
    }
    for (args) |a| c.lua_pushnumber(l, a);
    try pcall(l, @intCast(args.len), 0);
    return true;
}

/// Evaluate a Lua string (console). Pushes nothing; logs results.
pub fn evalString(l: L, code: []const u8) error{LuaError}!void {
    try load(l, code, "console");
    try pcall(l, 0, 0);
}

// ---------------------------------------------------------------- require through the VFS
fn searcher(ls: ?*c.State) callconv(.c) c_int {
    const l = ls.?;
    const name = bind.checkStr(l, 1);
    var path_buf: [512]u8 = undefined;
    var mod_path: []u8 = path_buf[0..0];
    if (name.len + 10 > path_buf.len) return 0;
    for (name, 0..) |ch, i| path_buf[i] = if (ch == '.') '/' else ch;
    mod_path = path_buf[0..name.len];

    var file_buf: [600]u8 = undefined;
    const candidates = [_][]const u8{
        std.fmt.bufPrint(&file_buf, "{s}.lua", .{mod_path}) catch return 0,
    };
    // 1. game files (can override runtime modules)
    for (candidates) |cand| {
        if (tryLoadVfs(l, cand)) return 2;
    }
    var init_buf: [600]u8 = undefined;
    const init_path = std.fmt.bufPrint(&init_buf, "{s}/init.lua", .{mod_path}) catch return 0;
    if (tryLoadVfs(l, init_path)) return 2;

    // 2. embedded runtime
    if (runtime.get(name)) |src| {
        var chunk_buf: [256]u8 = undefined;
        const chunk = std.fmt.bufPrint(&chunk_buf, "runtime/{s}.lua", .{mod_path}) catch "runtime";
        load(l, src, chunk) catch {
            bind.pushStr(l, last_error);
            c.lua_error(l);
        };
        bind.pushStr(l, chunk);
        return 2;
    }
    bind.pushFmt(l, "no file '{s}.lua' in game or runtime", .{mod_path});
    return 1;
}

fn tryLoadVfs(l: L, path: []const u8) bool {
    const data = engine.vfs.read(path) catch return false;
    defer engine.gpa.free(data);
    load(l, data, path) catch {
        bind.pushStr(l, last_error);
        c.lua_error(l);
    };
    bind.pushStr(l, path);
    return true;
}

fn luaPrint(ls: ?*c.State) callconv(.c) c_int {
    const l = ls.?;
    const n = c.lua_gettop(l);
    var buf: [4096]u8 = undefined;
    var len: usize = 0;
    var i: c_int = 1;
    while (i <= n) : (i += 1) {
        var sl: usize = 0;
        const s = c.luaL_tolstring(l, i, &sl);
        if (i > 1 and len < buf.len) {
            buf[len] = '\t';
            len += 1;
        }
        const take = @min(sl, buf.len - len);
        @memcpy(buf[len .. len + take], s[0..take]);
        len += take;
        c.lua_pop(l, 1);
    }
    log.write(.info, buf[0..len]);
    return 0;
}

/// loadfile/dofile replacements that read through the VFS.
fn luaLoadfile(ls: ?*c.State) callconv(.c) c_int {
    const l = ls.?;
    const path = bind.checkStr(l, 1);
    const data = engine.vfs.read(path) catch {
        c.lua_pushnil(l);
        bind.pushFmt(l, "cannot open {s}", .{path});
        return 2;
    };
    defer engine.gpa.free(data);
    var name_buf: [600]u8 = undefined;
    const name = util.bufPrintZ(&name_buf, "@{s}", .{path}) catch "@?";
    if (c.luaL_loadbufferx(l, data.ptr, data.len, name.ptr, "t") != c.OK) {
        c.lua_pushnil(l);
        c.lua_insert(l, -2);
        return 2;
    }
    return 1;
}

fn luaDofile(ls: ?*c.State) callconv(.c) c_int {
    const l = ls.?;
    const path = bind.checkStr(l, 1);
    const data = engine.vfs.read(path) catch bind.raise(l, "cannot open {s}", .{path});
    var name_buf: [600]u8 = undefined;
    const name = util.bufPrintZ(&name_buf, "@{s}", .{path}) catch "@?";
    const st = c.luaL_loadbufferx(l, data.ptr, data.len, name.ptr, "t");
    engine.gpa.free(data);
    if (st != c.OK) c.lua_error(l);
    const base = c.lua_gettop(l) - 1;
    c.lua_call(l, 0, c.MULTRET);
    return c.lua_gettop(l) - base;
}

/// math.log(x [, base]). Lua's own version takes a different path on Windows (built as C89:
/// log(x)/log(2)) than elsewhere (log2(x)), so the same script would get different bits.
fn mathLog(ls: ?*c.State) callconv(.c) c_int {
    const l = ls.?;
    const x = c.luaL_checknumber(l, 1);
    const t = c.lua_type(l, 2);
    const r = if (t == c.TNONE or t == c.TNIL) detmath.log(x) else blk: {
        const base = c.luaL_checknumber(l, 2);
        break :blk if (base == 2) detmath.log2(x) else if (base == 10) detmath.log10(x) else detmath.log(x) / detmath.log(base);
    };
    c.lua_pushnumber(l, r);
    return 1;
}

// ---------------------------------------------------------------- state creation
pub fn create() !L {
    const l = c.luaL_newstate() orelse return error.OutOfMemory;
    c.luaL_openlibs(l);

    // print -> log
    c.lua_pushcfunction(l, luaPrint);
    c.lua_setglobal(l, "print");
    c.lua_pushcfunction(l, luaLoadfile);
    c.lua_setglobal(l, "loadfile");
    c.lua_pushcfunction(l, luaDofile);
    c.lua_setglobal(l, "dofile");
    _ = c.lua_getglobal(l, "math");
    c.lua_pushcfunction(l, mathLog);
    c.lua_setfield(l, -2, "log");
    c.lua_pop(l, 1);

    // package.searchers = { preload, vfs }
    _ = c.lua_getglobal(l, "package");
    _ = c.lua_getfield(l, -1, "searchers");
    const searchers = c.lua_gettop(l);
    _ = c.lua_rawgeti(l, searchers, 1); // preload searcher
    c.lua_createtable(l, 2, 0);
    c.lua_insert(l, -2);
    c.lua_rawseti(l, -2, 1);
    c.lua_pushcfunction(l, searcher);
    c.lua_rawseti(l, -2, 2);
    c.lua_setfield(l, -3, "searchers");
    c.lua_pop(l, 2);

    // moon table with native modules
    c.lua_newtable(l);
    bind.pushStr(l, engine.version);
    c.lua_setfield(l, -2, "version");
    c.lua_pushboolean(l, @intFromBool(engine.is_web));
    c.lua_setfield(l, -2, "web");
    c.lua_pushboolean(l, @intFromBool(engine.headless));
    c.lua_setfield(l, -2, "headless");
    c.lua_setglobal(l, "moon");
    modules.openAll(l);

    engine.L = l;
    return l;
}

pub fn destroy(l: L) void {
    modules.beforeClose(l);
    c.lua_close(l);
    engine.L = null;
}

/// Boot the Lua runtime (moon.boot from the embedded runtime, or a game override).
pub fn boot(l: L) error{LuaError}!void {
    _ = c.lua_getglobal(l, "require");
    bind.pushStr(l, "moon.boot");
    try pcall(l, 1, 0);
}

pub fn memoryKb(l: L) f64 {
    const kb: f64 = @floatFromInt(c.lua_gc(l, c.GCCOUNT, @as(c_int, 0)));
    const b: f64 = @floatFromInt(c.lua_gc(l, c.GCCOUNTB, @as(c_int, 0)));
    return kb + b / 1024.0;
}
