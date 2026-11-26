//! Tests for the binding generator against a real Lua state.
const std = @import("std");
const c = @import("c.zig");
const bind = @import("bind.zig");

fn newState() *c.State {
    const l = c.luaL_newstate().?;
    c.luaL_openlibs(l);
    return l;
}

/// Run code; on error, fail the test with the message.
fn run(l: *c.State, code: [:0]const u8) !void {
    if (c.luaL_loadstring(l, code.ptr) != c.OK or c.lua_pcall(l, 0, 0, 0) != c.OK) {
        std.debug.print("lua error: {s}\n", .{bind.toStr(l, -1) orelse "?"});
        return error.LuaFailed;
    }
}

/// Run code expecting an error containing `needle`.
fn runErr(l: *c.State, code: [:0]const u8, needle: []const u8) !void {
    if (c.luaL_loadstring(l, code.ptr) != c.OK) return error.LoadFailed;
    if (c.lua_pcall(l, 0, 0, 0) == c.OK) return error.ExpectedError;
    const msg = bind.toStr(l, -1) orelse "";
    if (std.mem.indexOf(u8, msg, needle) == null) {
        std.debug.print("unexpected error message: {s}\n", .{msg});
        return error.WrongError;
    }
    c.lua_pop(l, 1);
}

const Opts = struct {
    speed: f32 = 1,
    name: []const u8 = "none",
    loop: bool = false,
    mode: enum { a, b } = .a,
};

const T = struct {
    fn add(a: i32, b: f64) f64 {
        return @as(f64, @floatFromInt(a)) + b;
    }
    fn greet(name: ?[]const u8) []const u8 {
        return if (name) |n| (if (std.mem.eql(u8, n, "x")) "hi x" else "hi ?") else "hi nobody";
    }
    fn multi() struct { i32, bool, []const u8 } {
        return .{ 7, true, "s" };
    }
    fn opts(o: ?Opts) struct { f32, []const u8, bool, []const u8 } {
        const v = o orelse Opts{};
        return .{ v.speed, v.name, v.loop, @tagName(v.mode) };
    }
    fn color(col: bind.Color) i64 {
        return bind.colorToU32(col);
    }
    fn fails(x: i32) !i32 {
        if (x < 0) return bind.fail("negative: {d}", .{x});
        return x;
    }
    fn table(l: *c.State, t: bind.Table) i64 {
        return @intCast(c.lua_rawlen(l, t.idx));
    }
};

const Counter = struct {
    pub const lua_meta = "test.Counter";
    n: i64 = 0,
    pub const lua_methods = .{ .inc = inc, .get = get };
    fn inc(self: *Counter, by: ?i64) void {
        self.n += by orelse 1;
    }
    fn get(self: *Counter) i64 {
        return self.n;
    }
};

fn newCounter() Counter {
    return .{};
}

test "bind conversions" {
    const l = newState();
    defer c.lua_close(l);
    c.lua_newtable(l);
    bind.setFuncs(l, "t", .{
        .add = T.add,
        .greet = T.greet,
        .multi = T.multi,
        .opts = T.opts,
        .color = T.color,
        .fails = T.fails,
        .table = T.table,
        .counter = newCounter,
    });
    c.lua_setglobal(l, "t");

    try run(l, "assert(t.add(2, 0.5) == 2.5)");
    try run(l, "assert(t.add(2.9, 1) == 3)"); // floats floor into int params
    try run(l, "assert(t.greet('x') == 'hi x' and t.greet() == 'hi nobody')");
    try run(l, "local a, b, c = t.multi(); assert(a == 7 and b == true and c == 's')");
    try run(l, "local s, n, lp, m = t.opts({speed = 2, name = 'q', loop = true, mode = 'b'}); assert(s == 2 and n == 'q' and lp and m == 'b')");
    try run(l, "local s, n, lp, m = t.opts(); assert(s == 1 and n == 'none' and not lp and m == 'a')");
    try run(l, "assert(t.color(0x11223344) == 0x11223344)");
    try run(l, "assert(t.color('#ff0000') == 0xff0000ff)");
    try run(l, "assert(t.color('white') == 0xffffffff)");
    try run(l, "assert(t.color({1, 0, 0, 0.5}) == 0xff000080)");
    try run(l, "assert(t.color({r = 0, g = 1, b = 0}) == 0x00ff00ff)");
    try run(l, "assert(t.table({1, 2, 3}) == 3)");
    try run(l, "local c = t.counter(); c:inc(); c:inc(5); assert(c:get() == 6)");
    try runErr(l, "t.fails(-3)", "negative: -3");
    try runErr(l, "t.add('x', 1)", "number expected");
    try runErr(l, "t.opts({mode = 'z'})", "invalid value 'z'");
    try runErr(l, "t.table(1)", "expected table");
    try runErr(l, "t.color(true)", "expected color");
}

test "hex colors" {
    try std.testing.expectEqual(@as(u32, 0xAABBCCFF), bind.colorToU32(bind.parseHexColor("#aabbcc").?));
    try std.testing.expectEqual(@as(u32, 0xFF0000FF), bind.colorToU32(bind.parseHexColor("f00").?));
    try std.testing.expect(bind.parseHexColor("#12") == null);
}
