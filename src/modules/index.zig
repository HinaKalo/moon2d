//! Registry of native modules exposed to Lua as `moon.<lua_name>`.
//!
//! A module declares:
//!   pub const lua_name = "gfx";
//!   pub const lua_api = .{ .fn_name = zigFn, ... };     // wrapped by bind.wrap
//!   pub const lua_docs = .{ .fn_name = .{ "params", "returns", "description" }, ... };
//!   pub fn luaOpen(l) void       (optional; module table is on top of the stack)
//!   pub fn luaClose(l) void      (optional; called before lua_close)
const std = @import("std");
const c = @import("../lua/c.zig");
const bind = @import("../lua/bind.zig");

pub const all = .{
    @import("sys.zig"),
    @import("gfx.zig"),
    @import("input.zig"),
    @import("audio.zig"),
    @import("fs.zig"),
    @import("json.zig"),
    @import("rng.zig"),
    @import("physics.zig"),
    @import("space.zig"),
    @import("props.zig"),
    @import("terrain.zig"),
    @import("gen.zig"),
    @import("tilemap.zig"),
    @import("path.zig"),
    @import("fx.zig"),
    @import("pack.zig"),
    @import("replica.zig"),
    @import("http.zig"),
    @import("net.zig"),
    @import("db.zig"),
    @import("crypto.zig"),
    @import("update.zig"),
};

pub fn openAll(l: *c.State) void {
    _ = c.lua_getglobal(l, "moon");
    inline for (all) |m| {
        c.lua_newtable(l);
        bind.setFuncs(l, "moon." ++ m.lua_name, m.lua_api);
        if (@hasDecl(m, "luaOpen")) m.luaOpen(l);
        c.lua_setfield(l, -2, m.lua_name);
    }
    c.lua_pop(l, 1);
}

pub fn beforeClose(l: *c.State) void {
    inline for (all) |m| {
        if (@hasDecl(m, "luaClose")) m.luaClose(l);
    }
}

// Every exported function must be documented and every doc must match a function.
test "lua docs cover every api function" {
    inline for (all) |m| {
        inline for (@typeInfo(@TypeOf(m.lua_api)).@"struct".field_names) |name| {
            if (!@hasField(@TypeOf(m.lua_docs), name)) @compileError("moon." ++ m.lua_name ++ "." ++ name ++ " has no lua_docs entry");
        }
        inline for (@typeInfo(@TypeOf(m.lua_docs)).@"struct".field_names) |name| {
            if (!@hasField(@TypeOf(m.lua_api), name)) @compileError("lua_docs entry moon." ++ m.lua_name ++ "." ++ name ++ " has no function");
        }
        if (@hasDecl(m, "lua_types")) {
            inline for (m.lua_types) |T| {
                inline for (@typeInfo(@TypeOf(T.lua_methods)).@"struct".field_names) |name| {
                    if (!@hasField(@TypeOf(T.lua_docs), name)) @compileError(T.lua_meta ++ ":" ++ name ++ " has no lua_docs entry");
                }
            }
        }
    }
}
