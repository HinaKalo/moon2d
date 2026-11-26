//! Web toolchain self-check (zig build web-check): runs Lua's error paths (setjmp/longjmp) inside
//! wasm under Node, without a browser. Exit code 0 = Lua errors are caught correctly.
const std = @import("std");
const c = @import("lua/c.zig");

fn cRaise(ls: ?*c.State) callconv(.c) c_int {
    c.luaL_error(ls.?, "%s", "raised from C");
}

pub fn main() u8 {
    const l = c.luaL_newstate() orelse return 10;
    defer c.lua_close(l);
    c.luaL_openlibs(l);
    c.lua_pushcfunction(l, cRaise);
    c.lua_setglobal(l, "craise");
    const code =
        \\local ok1, e1 = pcall(error, "boom")
        \\local ok2, e2 = pcall(craise)
        \\local co = coroutine.create(function() coroutine.yield(1); error("in coroutine") end)
        \\local _, y = coroutine.resume(co)
        \\local ok3, e3 = coroutine.resume(co)
        \\local ok4 = pcall(function() local t = nil; return t.x end)
        \\assert(not ok1 and e1:find("boom"), "pcall(error)")
        \\assert(not ok2 and e2:find("raised from C"), "luaL_error from C")
        \\assert(y == 1 and not ok3 and e3:find("in coroutine"), "coroutine error")
        \\assert(not ok4, "runtime error")
        \\return "lua error handling OK (" .. _VERSION .. ")"
    ;
    if (c.luaL_loadstring(l, code) != c.OK or c.lua_pcall(l, 0, 1, 0) != c.OK) {
        var len: usize = 0;
        const msg = c.lua_tolstring(l, -1, &len);
        std.debug.print("FAIL: {s}\n", .{if (msg) |m| m[0..len] else "?"});
        return 1;
    }
    var len: usize = 0;
    const msg = c.lua_tolstring(l, -1, &len).?;
    std.debug.print("{s}\n", .{msg[0..len]});
    return 0;
}
