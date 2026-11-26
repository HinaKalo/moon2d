//! Comptime Lua binding generator.
//!
//! A Zig function `fn (a: f32, b: ?[]const u8) !T` becomes a `lua_CFunction` that checks
//! and converts every argument and pushes the result. Conventions:
//!
//!   * `*c.State` as a parameter receives the raw state (does not consume a Lua argument).
//!   * Numbers: any int/float type. Floats passed for int params are floored (Lua math often yields floats).
//!   * Strings: `[]const u8` / `[:0]const u8` (borrowed from the Lua stack, valid during the call).
//!   * `?T`: nil/none -> null.
//!   * Enums: Lua string with the field name.
//!   * `Color`: hex integer 0xRRGGBBAA, "#rrggbb[aa]", a color name, or {r,g,b,a} with 0..1 floats.
//!   * `Vec2`: {x=,y=} or {1,2}.  `Rect`: {x=,y=,w=,h=} or {1,2,3,4}.
//!   * `Table`, `Function`, `Any`, `Index`: stack index markers for manual handling.
//!   * Plain structs: read from an options table, field by field, missing fields keep defaults.
//!   * `*T` where T declares `lua_meta`: userdata of that type (checked).
//!   * Return values: void, scalars, strings, optionals, tuples (multiple results), structs (tables),
//!     `Pushed` (function already pushed N values), error unions (raise "fn: message").
const std = @import("std");
const util = @import("../core/util.zig");
const c = @import("c.zig");
const rl = @import("raylib");

pub const L = *c.State;

pub const Vec2 = rl.Vector2;
pub const Rect = rl.Rectangle;
pub const Color = rl.Color;

/// Stack index of a table argument.
pub const Table = struct { idx: c_int };
/// Stack index of a function argument.
pub const Function = struct { idx: c_int };
/// Stack index of any value (argument must be present, may be nil).
pub const Any = struct { idx: c_int };
/// Stack index of an optional value of any type (may be absent).
pub const Index = struct { idx: c_int };
/// Returned by functions that pushed their results manually.
pub const Pushed = struct { n: c_int };
/// Remaining arguments starting at this index.
pub const Rest = struct { first: c_int, count: c_int };

// ---------------------------------------------------------------- error message plumbing
threadlocal var err_buf: [1024]u8 = undefined;
threadlocal var err_len: usize = 0;

/// Set a formatted error message and return error.Lua; the wrapper raises it in Lua.
pub fn fail(comptime fmt: []const u8, args: anytype) error{Lua} {
    const s = std.fmt.bufPrint(&err_buf, fmt, args) catch blk: {
        const t = "(error message too long)";
        @memcpy(err_buf[0..t.len], t);
        break :blk err_buf[0..t.len];
    };
    err_len = s.len;
    return error.Lua;
}

/// Raise a Lua error immediately (longjmp). Only call when no Zig cleanup is pending.
pub fn raise(l: L, comptime fmt: []const u8, args: anytype) noreturn {
    var buf: [1024]u8 = undefined;
    const s = util.bufPrintZ(&buf, fmt, args) catch "error";
    c.luaL_error(l, "%s", s.ptr);
}

// ---------------------------------------------------------------- small helpers
pub fn typeName(l: L, idx: c_int) []const u8 {
    return std.mem.span(c.lua_typename(l, c.lua_type(l, idx)));
}

pub fn toStr(l: L, idx: c_int) ?[:0]const u8 {
    var len: usize = 0;
    const p = c.lua_tolstring(l, idx, &len) orelse return null;
    return p[0..len :0];
}

pub fn checkStr(l: L, idx: c_int) [:0]const u8 {
    var len: usize = 0;
    const p = c.luaL_checklstring(l, idx, &len);
    return p[0..len :0];
}

pub fn pushStr(l: L, s: []const u8) void {
    _ = c.lua_pushlstring(l, s.ptr, s.len);
}

pub fn pushFmt(l: L, comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch buf[0..];
    pushStr(l, s);
}

pub fn absIndex(l: L, idx: c_int) c_int {
    return c.lua_absindex(l, idx);
}

/// Read field `name` of table at `idx` as number, or default.
pub fn fieldNum(l: L, idx: c_int, name: [:0]const u8, def: f64) f64 {
    _ = c.lua_getfield(l, idx, name.ptr);
    defer c.lua_pop(l, 1);
    if (c.lua_type(l, -1) == c.TNUMBER) return c.lua_tonumberx(l, -1, null);
    return def;
}

pub fn fieldBool(l: L, idx: c_int, name: [:0]const u8, def: bool) bool {
    _ = c.lua_getfield(l, idx, name.ptr);
    defer c.lua_pop(l, 1);
    if (c.lua_isnoneornil(l, -1)) return def;
    return c.lua_toboolean(l, -1) != 0;
}

pub fn setNum(l: L, idx: c_int, name: [:0]const u8, v: f64) void {
    const a = absIndex(l, idx);
    c.lua_pushnumber(l, v);
    c.lua_setfield(l, a, name.ptr);
}

pub fn setInt(l: L, idx: c_int, name: [:0]const u8, v: i64) void {
    const a = absIndex(l, idx);
    c.lua_pushinteger(l, v);
    c.lua_setfield(l, a, name.ptr);
}

pub fn setStr(l: L, idx: c_int, name: [:0]const u8, v: []const u8) void {
    const a = absIndex(l, idx);
    pushStr(l, v);
    c.lua_setfield(l, a, name.ptr);
}

pub fn setBool(l: L, idx: c_int, name: [:0]const u8, v: bool) void {
    const a = absIndex(l, idx);
    c.lua_pushboolean(l, @intFromBool(v));
    c.lua_setfield(l, a, name.ptr);
}

// ---------------------------------------------------------------- colors
const named_colors = std.StaticStringMap(u32).initComptime(.{
    .{ "white", 0xFFFFFFFF },       .{ "black", 0x000000FF },     .{ "red", 0xE6293FFF },
    .{ "green", 0x00E430FF },       .{ "blue", 0x0079F1FF },      .{ "yellow", 0xFDF900FF },
    .{ "orange", 0xFFA100FF },      .{ "purple", 0xC87AFFFF },    .{ "pink", 0xFF6DC2FF },
    .{ "gray", 0x828282FF },        .{ "grey", 0x828282FF },      .{ "darkgray", 0x505050FF },
    .{ "lightgray", 0xC8C8C8FF },   .{ "brown", 0x7F6A4FFF },     .{ "skyblue", 0x66BFFFFF },
    .{ "transparent", 0x00000000 }, .{ "blank", 0x00000000 },     .{ "magenta", 0xFF00FFFF },
    .{ "cyan", 0x00FFFFFF },        .{ "gold", 0xFFCB00FF },      .{ "lime", 0x009E2FFF },
    .{ "maroon", 0xBE2137FF },      .{ "beige", 0xD3B083FF },     .{ "violet", 0x873CBEFF },
    .{ "darkblue", 0x0052ACFF },    .{ "darkgreen", 0x00752CFF }, .{ "raywhite", 0xF5F5F5FF },
});

pub fn colorFromU32(v: u32) Color {
    return .{ .r = @truncate(v >> 24), .g = @truncate(v >> 16), .b = @truncate(v >> 8), .a = @truncate(v) };
}

pub fn colorToU32(col: Color) u32 {
    return (@as(u32, col.r) << 24) | (@as(u32, col.g) << 16) | (@as(u32, col.b) << 8) | col.a;
}

pub fn parseHexColor(s: []const u8) ?Color {
    var h = s;
    if (h.len > 0 and h[0] == '#') h = h[1..];
    if (h.len != 6 and h.len != 8 and h.len != 3) return null;
    if (h.len == 3) {
        var v: u32 = 0;
        for (h) |ch| {
            const d = std.fmt.charToDigit(ch, 16) catch return null;
            v = (v << 8) | (@as(u32, d) * 17);
        }
        return colorFromU32((v << 8) | 0xFF);
    }
    const v = std.fmt.parseInt(u32, h, 16) catch return null;
    return colorFromU32(if (h.len == 6) (v << 8) | 0xFF else v);
}

fn unit(x: f64) u8 {
    const cl = std.math.clamp(x, 0.0, 1.0);
    return @intFromFloat(@round(cl * 255.0));
}

pub fn toColor(l: L, idx: c_int) ?Color {
    switch (c.lua_type(l, idx)) {
        c.TNUMBER => {
            const n = c.lua_tointegerx(l, idx, null);
            return colorFromU32(@truncate(@as(u64, @bitCast(n))));
        },
        c.TSTRING => {
            const s = toStr(l, idx).?;
            if (named_colors.get(s)) |v| return colorFromU32(v);
            return parseHexColor(s);
        },
        c.TTABLE => {
            const a = absIndex(l, idx);
            var vals: [4]f64 = .{ 1, 1, 1, 1 };
            const keys = [_][:0]const u8{ "r", "g", "b", "a" };
            for (0..4) |i| {
                if (c.lua_rawgeti(l, a, @intCast(i + 1)) == c.TNUMBER) {
                    vals[i] = c.lua_tonumberx(l, -1, null);
                } else {
                    c.lua_pop(l, 1);
                    _ = c.lua_getfield(l, a, keys[i].ptr);
                    if (c.lua_type(l, -1) == c.TNUMBER) vals[i] = c.lua_tonumberx(l, -1, null);
                }
                c.lua_pop(l, 1);
            }
            return .{ .r = unit(vals[0]), .g = unit(vals[1]), .b = unit(vals[2]), .a = unit(vals[3]) };
        },
        else => return null,
    }
}

fn checkColor(l: L, idx: c_int) Color {
    return toColor(l, idx) orelse raise(l, "bad argument #{d}: expected color (0xRRGGBBAA, '#hex', name or {{r,g,b,a}}), got {s}", .{ idx, typeName(l, idx) });
}

// ---------------------------------------------------------------- vectors
fn tableNumAt(l: L, a: c_int, i: c_int, key: [:0]const u8) ?f32 {
    var t = c.lua_getfield(l, a, key.ptr);
    if (t != c.TNUMBER) {
        c.lua_pop(l, 1);
        t = c.lua_rawgeti(l, a, i);
    }
    defer c.lua_pop(l, 1);
    if (t != c.TNUMBER) return null;
    return @floatCast(c.lua_tonumberx(l, -1, null));
}

pub fn toVec2(l: L, idx: c_int) ?Vec2 {
    if (c.lua_type(l, idx) != c.TTABLE) return null;
    const a = absIndex(l, idx);
    return .{ .x = tableNumAt(l, a, 1, "x") orelse 0, .y = tableNumAt(l, a, 2, "y") orelse 0 };
}

pub fn toRect(l: L, idx: c_int) ?Rect {
    if (c.lua_type(l, idx) != c.TTABLE) return null;
    const a = absIndex(l, idx);
    return .{
        .x = tableNumAt(l, a, 1, "x") orelse 0,
        .y = tableNumAt(l, a, 2, "y") orelse 0,
        .width = tableNumAt(l, a, 3, "w") orelse (tableNumAt(l, a, 3, "width") orelse 0),
        .height = tableNumAt(l, a, 4, "h") orelse (tableNumAt(l, a, 4, "height") orelse 0),
    };
}

// ---------------------------------------------------------------- userdata
pub fn hasMeta(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"opaque", .@"union", .@"enum" => @hasDecl(T, "lua_meta"),
        else => false,
    };
}

/// Push a new userdata holding `value`, with T's metatable.
pub fn pushUser(l: L, comptime T: type, value: T) *T {
    const p: *T = @ptrCast(@alignCast(c.lua_newuserdatauv(l, @sizeOf(T), 1).?));
    p.* = value;
    if (c.luaL_getmetatable(l, T.lua_meta) == c.TNIL) {
        c.lua_pop(l, 1);
        registerType(l, T);
        _ = c.luaL_getmetatable(l, T.lua_meta);
    }
    _ = c.lua_setmetatable(l, -2);
    return p;
}

pub fn checkUser(l: L, comptime T: type, idx: c_int) *T {
    const p = c.luaL_testudata(l, idx, T.lua_meta) orelse
        raise(l, "bad argument #{d}: expected {s}, got {s}", .{ idx, T.lua_meta, typeName(l, idx) });
    return @ptrCast(@alignCast(p));
}

pub fn testUser(l: L, comptime T: type, idx: c_int) ?*T {
    const p = c.luaL_testudata(l, idx, T.lua_meta) orelse return null;
    return @ptrCast(@alignCast(p));
}

fn gcThunk(comptime T: type) c.CFunction {
    return struct {
        fn f(ls: ?*c.State) callconv(.c) c_int {
            const l = ls.?;
            const p: *T = @ptrCast(@alignCast(c.lua_touserdata(l, 1) orelse return 0));
            p.luaGc();
            return 0;
        }
    }.f;
}

fn tostringThunk(comptime T: type) c.CFunction {
    return struct {
        fn f(ls: ?*c.State) callconv(.c) c_int {
            const l = ls.?;
            const p = c.lua_touserdata(l, 1);
            pushFmt(l, "{s}: 0x{x}", .{ T.lua_meta, @intFromPtr(p) });
            return 1;
        }
    }.f;
}

/// Create T's metatable: __index = methods (+ optional __index fallback `luaIndex`), __gc, __close, __tostring.
pub fn registerType(l: L, comptime T: type) void {
    if (c.luaL_newmetatable(l, T.lua_meta) == 0) {
        c.lua_pop(l, 1);
        return;
    }
    const mt = c.lua_gettop(l);
    // methods table
    c.lua_newtable(l);
    if (@hasDecl(T, "lua_methods")) {
        inline for (@typeInfo(@TypeOf(T.lua_methods)).@"struct".field_names) |name| {
            c.lua_pushcfunction(l, wrap(@field(T.lua_methods, name), T.lua_meta ++ ":" ++ name));
            c.lua_setfield(l, -2, name);
        }
    }
    if (@hasDecl(T, "luaIndex")) {
        // __index(self, key): methods first, then custom getter
        c.lua_pushcclosure(l, struct {
            fn f(ls: ?*c.State) callconv(.c) c_int {
                const s = ls.?;
                c.lua_pushvalue(s, 2);
                if (c.lua_rawget(s, c.upvalueindex(1)) != c.TNIL) return 1;
                c.lua_pop(s, 1);
                return wrap(T.luaIndex, T.lua_meta ++ ".__index")(s);
            }
        }.f, 1);
    }
    c.lua_setfield(l, mt, "__index");
    if (@hasDecl(T, "luaNewIndex")) {
        c.lua_pushcfunction(l, wrap(T.luaNewIndex, T.lua_meta ++ ".__newindex"));
        c.lua_setfield(l, mt, "__newindex");
    }
    if (@hasDecl(T, "luaGc")) {
        c.lua_pushcfunction(l, gcThunk(T));
        c.lua_setfield(l, mt, "__gc");
        c.lua_pushcfunction(l, gcThunk(T));
        c.lua_setfield(l, mt, "__close");
    }
    if (@hasDecl(T, "luaToString")) {
        c.lua_pushcfunction(l, wrap(T.luaToString, T.lua_meta ++ ".__tostring"));
    } else {
        c.lua_pushcfunction(l, tostringThunk(T));
    }
    c.lua_setfield(l, mt, "__tostring");
    if (@hasDecl(T, "luaEq")) {
        c.lua_pushcfunction(l, wrap(T.luaEq, T.lua_meta ++ ".__eq"));
        c.lua_setfield(l, mt, "__eq");
    }
    if (@hasDecl(T, "luaLen")) {
        c.lua_pushcfunction(l, wrap(T.luaLen, T.lua_meta ++ ".__len"));
        c.lua_setfield(l, mt, "__len");
    }
    pushStr(l, T.lua_meta);
    c.lua_setfield(l, mt, "__name");
    c.lua_pop(l, 1);
}

// ---------------------------------------------------------------- argument conversion
fn isStackRef(comptime T: type) bool {
    const U = switch (@typeInfo(T)) {
        .optional => |o| o.child,
        else => T,
    };
    return U == Table or U == Function or U == Any or U == Index;
}

fn isString(comptime T: type) bool {
    return T == []const u8 or T == [:0]const u8;
}

fn consumesArg(comptime T: type) bool {
    return T != *c.State and T != Rest;
}

pub fn get(l: L, comptime T: type, idx: c_int) T {
    if (T == bool) return c.lua_toboolean(l, idx) != 0;
    if (T == Color) return checkColor(l, idx);
    if (T == Vec2) return toVec2(l, idx) orelse raise(l, "bad argument #{d}: expected vec2 table {{x,y}}, got {s}", .{ idx, typeName(l, idx) });
    if (T == Rect) return toRect(l, idx) orelse raise(l, "bad argument #{d}: expected rect table {{x,y,w,h}}, got {s}", .{ idx, typeName(l, idx) });
    if (T == Table) {
        if (c.lua_type(l, idx) != c.TTABLE) raise(l, "bad argument #{d}: expected table, got {s}", .{ idx, typeName(l, idx) });
        return .{ .idx = absIndex(l, idx) };
    }
    if (T == Function) {
        if (c.lua_type(l, idx) != c.TFUNCTION) raise(l, "bad argument #{d}: expected function, got {s}", .{ idx, typeName(l, idx) });
        return .{ .idx = absIndex(l, idx) };
    }
    if (T == Any) {
        c.luaL_checkany(l, idx);
        return .{ .idx = absIndex(l, idx) };
    }
    if (T == Index) return .{ .idx = absIndex(l, idx) };
    if (comptime isString(T)) return checkStr(l, idx);
    switch (@typeInfo(T)) {
        .int => {
            const n = c.luaL_checknumber(l, idx);
            if (std.math.isNan(n)) return 0;
            const lo: f64 = @floatFromInt(std.math.minInt(T));
            const hi: f64 = @floatFromInt(std.math.maxInt(T));
            return @intFromFloat(std.math.clamp(@floor(n), lo, hi));
        },
        .float => return @floatCast(c.luaL_checknumber(l, idx)),
        .optional => |o| {
            if (c.lua_isnoneornil(l, idx)) return null;
            return get(l, o.child, idx);
        },
        .@"enum" => {
            const s = checkStr(l, idx);
            return std.meta.stringToEnum(T, s) orelse raise(l, "bad argument #{d}: invalid option '{s}' (expected one of: {s})", .{ idx, s, comptime enumList(T) });
        },
        .pointer => |p| {
            if (comptime (p.size == .one and hasMeta(p.child))) return checkUser(l, p.child, idx);
            @compileError("unsupported pointer argument type " ++ @typeName(T));
        },
        .@"struct" => {
            if (comptime hasMeta(T)) return checkUser(l, T, idx).*;
            return getStruct(l, T, idx);
        },
        else => @compileError("unsupported argument type " ++ @typeName(T)),
    }
}

fn enumList(comptime T: type) []const u8 {
    comptime {
        var s: []const u8 = "";
        for (@typeInfo(T).@"enum".field_names, 0..) |name, i| {
            s = s ++ (if (i > 0) ", " else "") ++ name;
        }
        return s;
    }
}

/// Read a plain struct from an options table. Missing fields keep their defaults; a nil/none argument
/// returns all defaults.
pub fn getStruct(l: L, comptime T: type, idx: c_int) T {
    var out: T = .{};
    if (c.lua_isnoneornil(l, idx)) return out;
    if (c.lua_type(l, idx) != c.TTABLE) raise(l, "bad argument #{d}: expected options table, got {s}", .{ idx, typeName(l, idx) });
    const a = absIndex(l, idx);
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, FT| {
        const t = c.lua_getfield(l, a, name);
        if (t != c.TNIL) {
            @field(out, name) = getField(l, FT, -1, name);
        }
        // Stack-index fields (Table/Function/Any/Index) must stay on the stack while the call runs;
        // the C function's stack is discarded when it returns.
        if (!(comptime isStackRef(FT)) or t == c.TNIL) c.lua_pop(l, 1);
    }
    return out;
}

fn getField(l: L, comptime T: type, idx: c_int, comptime name: []const u8) T {
    switch (@typeInfo(T)) {
        .optional => |o| {
            if (c.lua_isnoneornil(l, idx)) return null;
            return getField(l, o.child, idx, name);
        },
        else => {},
    }
    if (T == bool) return c.lua_toboolean(l, idx) != 0;
    if (T == Color) return toColor(l, idx) orelse raise(l, "option '{s}': expected color", .{name});
    if (T == Vec2) return toVec2(l, idx) orelse raise(l, "option '{s}': expected {{x,y}}", .{name});
    if (T == Rect) return toRect(l, idx) orelse raise(l, "option '{s}': expected {{x,y,w,h}}", .{name});
    if (T == Index or T == Any) return .{ .idx = absIndex(l, idx) };
    if (T == Table) {
        if (c.lua_type(l, idx) != c.TTABLE) raise(l, "option '{s}': expected table, got {s}", .{ name, typeName(l, idx) });
        return .{ .idx = absIndex(l, idx) };
    }
    if (T == Function) {
        if (c.lua_type(l, idx) != c.TFUNCTION) raise(l, "option '{s}': expected function, got {s}", .{ name, typeName(l, idx) });
        return .{ .idx = absIndex(l, idx) };
    }
    if (comptime isString(T)) {
        if (c.lua_type(l, idx) != c.TSTRING) raise(l, "option '{s}': expected string, got {s}", .{ name, typeName(l, idx) });
        return toStr(l, idx).?;
    }
    switch (@typeInfo(T)) {
        .int => {
            if (c.lua_type(l, idx) != c.TNUMBER) raise(l, "option '{s}': expected number, got {s}", .{ name, typeName(l, idx) });
            const n = c.lua_tonumberx(l, idx, null);
            const lo: f64 = @floatFromInt(std.math.minInt(T));
            const hi: f64 = @floatFromInt(std.math.maxInt(T));
            return @intFromFloat(std.math.clamp(@floor(n), lo, hi));
        },
        .float => {
            if (c.lua_type(l, idx) != c.TNUMBER) raise(l, "option '{s}': expected number, got {s}", .{ name, typeName(l, idx) });
            return @floatCast(c.lua_tonumberx(l, idx, null));
        },
        .@"enum" => {
            const s = toStr(l, idx) orelse raise(l, "option '{s}': expected string", .{name});
            return std.meta.stringToEnum(T, s) orelse raise(l, "option '{s}': invalid value '{s}' (expected one of: {s})", .{ name, s, comptime enumList(T) });
        },
        .pointer => |p| {
            if (comptime (p.size == .one and hasMeta(p.child))) return checkUser(l, p.child, idx);
            @compileError("unsupported option pointer type " ++ @typeName(T));
        },
        .@"struct" => {
            if (comptime hasMeta(T)) return checkUser(l, T, idx).*;
            return getStruct(l, T, idx);
        },
        else => @compileError("unsupported option type " ++ @typeName(T)),
    }
}

// ---------------------------------------------------------------- result conversion
pub fn push(l: L, value: anytype) c_int {
    const T = @TypeOf(value);
    if (T == void) return 0;
    if (T == Pushed) return value.n;
    if (T == bool) {
        c.lua_pushboolean(l, @intFromBool(value));
        return 1;
    }
    if (T == Color) {
        c.lua_pushinteger(l, colorToU32(value));
        return 1;
    }
    if (T == Vec2) {
        c.lua_pushnumber(l, value.x);
        c.lua_pushnumber(l, value.y);
        return 2;
    }
    if (T == Rect) {
        c.lua_pushnumber(l, value.x);
        c.lua_pushnumber(l, value.y);
        c.lua_pushnumber(l, value.width);
        c.lua_pushnumber(l, value.height);
        return 4;
    }
    if (comptime isString(T)) {
        pushStr(l, value);
        return 1;
    }
    switch (@typeInfo(T)) {
        .int, .comptime_int => {
            c.lua_pushinteger(l, @intCast(value));
            return 1;
        },
        .float, .comptime_float => {
            c.lua_pushnumber(l, @floatCast(value));
            return 1;
        },
        .optional => {
            if (value) |v| return push(l, v);
            c.lua_pushnil(l);
            return 1;
        },
        .@"enum" => {
            pushStr(l, @tagName(value));
            return 1;
        },
        .pointer => |p| {
            if (p.size == .slice and p.child == u8) {
                pushStr(l, value);
                return 1;
            }
            if (p.size == .one) {
                // string literal
                if (@typeInfo(p.child) == .array and @typeInfo(p.child).array.child == u8) {
                    pushStr(l, value);
                    return 1;
                }
            }
            @compileError("unsupported return pointer type " ++ @typeName(T));
        },
        .@"struct" => |s| {
            if (comptime hasMeta(T)) {
                _ = pushUser(l, T, value);
                return 1;
            }
            if (s.is_tuple) {
                var n: c_int = 0;
                inline for (s.field_names) |name| n += push(l, @field(value, name));
                return n;
            }
            c.lua_createtable(l, 0, s.field_names.len);
            inline for (s.field_names) |name| {
                _ = push(l, @field(value, name));
                c.lua_setfield(l, -2, name);
            }
            return 1;
        },
        .error_union => @compileError("nested error unions not supported"),
        else => @compileError("unsupported return type " ++ @typeName(T)),
    }
}

// ---------------------------------------------------------------- function wrapper
pub fn wrap(comptime func: anytype, comptime name: []const u8) c.CFunction {
    const F = @TypeOf(func);
    const info = @typeInfo(F).@"fn";
    // A function that already has the raw C signature is used as is.
    if (F == fn (?*c.State) callconv(.c) c_int) return func;
    return struct {
        fn thunk(ls: ?*c.State) callconv(.c) c_int {
            const l = ls.?;
            var args: std.meta.ArgsTuple(F) = undefined;
            comptime var lua_idx: c_int = 1;
            inline for (info.param_types, 0..) |pt, i| {
                const PT = pt.?;
                if (PT == *c.State) {
                    args[i] = l;
                } else if (PT == Rest) {
                    const top = c.lua_gettop(l);
                    args[i] = .{ .first = lua_idx, .count = @max(0, top - lua_idx + 1) };
                } else {
                    args[i] = get(l, PT, lua_idx);
                }
                if (comptime consumesArg(PT)) lua_idx += 1;
            }
            const R = info.return_type.?;
            switch (@typeInfo(R)) {
                .error_union => {
                    const result = @call(.auto, func, args) catch |e| {
                        if (e == error.Lua) {
                            c.luaL_where(l, 1);
                            pushStr(l, name);
                            pushStr(l, ": ");
                            pushStr(l, err_buf[0..err_len]);
                            c.lua_concat(l, 4);
                            c.lua_error(l);
                        }
                        raise(l, "{s}: {s}", .{ name, @errorName(e) });
                    };
                    return push(l, result);
                },
                else => return push(l, @call(.auto, func, args)),
            }
        }
    }.thunk;
}

/// Register all functions of `api` (a struct literal of name = fn) into the table at the top of the stack.
pub fn setFuncs(l: L, comptime prefix: []const u8, comptime api: anytype) void {
    inline for (@typeInfo(@TypeOf(api)).@"struct".field_names) |name| {
        c.lua_pushcfunction(l, wrap(@field(api, name), prefix ++ "." ++ name));
        c.lua_setfield(l, -2, name);
    }
}

// ---------------------------------------------------------------- registry references
pub const Ref = struct {
    id: c_int = c.NOREF,

    pub fn create(l: L, idx: c_int) Ref {
        c.lua_pushvalue(l, idx);
        return .{ .id = c.luaL_ref(l, c.REGISTRYINDEX) };
    }
    pub fn push(self: Ref, l: L) c_int {
        return c.lua_rawgeti(l, c.REGISTRYINDEX, self.id);
    }
    pub fn release(self: *Ref, l: L) void {
        if (self.id != c.NOREF and self.id != c.REFNIL) c.luaL_unref(l, c.REGISTRYINDEX, self.id);
        self.id = c.NOREF;
    }
    pub fn valid(self: Ref) bool {
        return self.id != c.NOREF and self.id != c.REFNIL;
    }
};
