//! Hand-written Lua 5.4 C API declarations (no translate-c).
//! Mirrors lua.h / lauxlib.h / lualib.h of Lua 5.4.9. Macros are re-implemented as inline fns.

pub const State = opaque {};
pub const Number = f64;
pub const Integer = i64;
pub const Unsigned = u64;
pub const KContext = isize;
pub const CFunction = *const fn (?*State) callconv(.c) c_int;
pub const KFunction = *const fn (?*State, c_int, KContext) callconv(.c) c_int;
pub const Reader = *const fn (?*State, ?*anyopaque, *usize) callconv(.c) ?[*]const u8;
pub const Writer = *const fn (?*State, ?*const anyopaque, usize, ?*anyopaque) callconv(.c) c_int;
pub const Alloc = *const fn (?*anyopaque, ?*anyopaque, usize, usize) callconv(.c) ?*anyopaque;
pub const WarnFunction = *const fn (?*anyopaque, [*:0]const u8, c_int) callconv(.c) void;
pub const Hook = *const fn (?*State, *Debug) callconv(.c) void;

pub const IDSIZE = 60;
pub const Debug = extern struct {
    event: c_int,
    name: ?[*:0]const u8,
    namewhat: ?[*:0]const u8,
    what: ?[*:0]const u8,
    source: ?[*:0]const u8,
    srclen: usize,
    currentline: c_int,
    linedefined: c_int,
    lastlinedefined: c_int,
    nups: u8,
    nparams: u8,
    isvararg: u8,
    istailcall: u8,
    ftransfer: c_ushort,
    ntransfer: c_ushort,
    short_src: [IDSIZE]u8,
    i_ci: ?*anyopaque,
};

pub const Reg = extern struct {
    name: ?[*:0]const u8,
    func: ?CFunction,
};

// ------------------------------------------------------------------ constants
pub const MULTRET: c_int = -1;
pub const MAXSTACK: c_int = 1000000;
pub const REGISTRYINDEX: c_int = -MAXSTACK - 1000;
pub const RIDX_MAINTHREAD: Integer = 1;
pub const RIDX_GLOBALS: Integer = 2;

pub const OK: c_int = 0;
pub const YIELD: c_int = 1;
pub const ERRRUN: c_int = 2;
pub const ERRSYNTAX: c_int = 3;
pub const ERRMEM: c_int = 4;
pub const ERRERR: c_int = 5;

pub const TNONE: c_int = -1;
pub const TNIL: c_int = 0;
pub const TBOOLEAN: c_int = 1;
pub const TLIGHTUSERDATA: c_int = 2;
pub const TNUMBER: c_int = 3;
pub const TSTRING: c_int = 4;
pub const TTABLE: c_int = 5;
pub const TFUNCTION: c_int = 6;
pub const TUSERDATA: c_int = 7;
pub const TTHREAD: c_int = 8;

pub const GCSTOP: c_int = 0;
pub const GCRESTART: c_int = 1;
pub const GCCOLLECT: c_int = 2;
pub const GCCOUNT: c_int = 3;
pub const GCCOUNTB: c_int = 4;
pub const GCSTEP: c_int = 5;

pub const NOREF: c_int = -2;
pub const REFNIL: c_int = -1;

pub const MASKCALL: c_int = 1 << 0;
pub const MASKRET: c_int = 1 << 1;
pub const MASKLINE: c_int = 1 << 2;
pub const MASKCOUNT: c_int = 1 << 3;

// ------------------------------------------------------------------ lua.h
pub extern fn lua_newstate(f: Alloc, ud: ?*anyopaque) ?*State;
pub extern fn lua_close(L: *State) void;
pub extern fn lua_newthread(L: *State) *State;
pub extern fn lua_closethread(L: *State, from: ?*State) c_int;
pub extern fn lua_atpanic(L: *State, panicf: CFunction) ?CFunction;

pub extern fn lua_absindex(L: *State, idx: c_int) c_int;
pub extern fn lua_gettop(L: *State) c_int;
pub extern fn lua_settop(L: *State, idx: c_int) void;
pub extern fn lua_pushvalue(L: *State, idx: c_int) void;
pub extern fn lua_rotate(L: *State, idx: c_int, n: c_int) void;
pub extern fn lua_copy(L: *State, fromidx: c_int, toidx: c_int) void;
pub extern fn lua_checkstack(L: *State, n: c_int) c_int;
pub extern fn lua_xmove(from: *State, to: *State, n: c_int) void;

pub extern fn lua_isnumber(L: *State, idx: c_int) c_int;
pub extern fn lua_isstring(L: *State, idx: c_int) c_int;
pub extern fn lua_iscfunction(L: *State, idx: c_int) c_int;
pub extern fn lua_isinteger(L: *State, idx: c_int) c_int;
pub extern fn lua_isuserdata(L: *State, idx: c_int) c_int;
pub extern fn lua_type(L: *State, idx: c_int) c_int;
pub extern fn lua_typename(L: *State, tp: c_int) [*:0]const u8;

pub extern fn lua_tonumberx(L: *State, idx: c_int, isnum: ?*c_int) Number;
pub extern fn lua_tointegerx(L: *State, idx: c_int, isnum: ?*c_int) Integer;
pub extern fn lua_toboolean(L: *State, idx: c_int) c_int;
pub extern fn lua_tolstring(L: *State, idx: c_int, len: ?*usize) ?[*]const u8;
pub extern fn lua_rawlen(L: *State, idx: c_int) Unsigned;
pub extern fn lua_tocfunction(L: *State, idx: c_int) ?CFunction;
pub extern fn lua_touserdata(L: *State, idx: c_int) ?*anyopaque;
pub extern fn lua_tothread(L: *State, idx: c_int) ?*State;
pub extern fn lua_topointer(L: *State, idx: c_int) ?*const anyopaque;

pub extern fn lua_rawequal(L: *State, idx1: c_int, idx2: c_int) c_int;
pub extern fn lua_compare(L: *State, idx1: c_int, idx2: c_int, op: c_int) c_int;

pub extern fn lua_pushnil(L: *State) void;
pub extern fn lua_pushnumber(L: *State, n: Number) void;
pub extern fn lua_pushinteger(L: *State, n: Integer) void;
pub extern fn lua_pushlstring(L: *State, s: [*]const u8, len: usize) [*:0]const u8;
pub extern fn lua_pushstring(L: *State, s: ?[*:0]const u8) ?[*:0]const u8;
pub extern fn lua_pushfstring(L: *State, fmt: [*:0]const u8, ...) [*:0]const u8;
pub extern fn lua_pushcclosure(L: *State, f: CFunction, n: c_int) void;
pub extern fn lua_pushboolean(L: *State, b: c_int) void;
pub extern fn lua_pushlightuserdata(L: *State, p: ?*anyopaque) void;
pub extern fn lua_pushthread(L: *State) c_int;

pub extern fn lua_getglobal(L: *State, name: [*:0]const u8) c_int;
pub extern fn lua_gettable(L: *State, idx: c_int) c_int;
pub extern fn lua_getfield(L: *State, idx: c_int, k: [*:0]const u8) c_int;
pub extern fn lua_geti(L: *State, idx: c_int, n: Integer) c_int;
pub extern fn lua_rawget(L: *State, idx: c_int) c_int;
pub extern fn lua_rawgeti(L: *State, idx: c_int, n: Integer) c_int;
pub extern fn lua_rawgetp(L: *State, idx: c_int, p: ?*const anyopaque) c_int;
pub extern fn lua_createtable(L: *State, narr: c_int, nrec: c_int) void;
pub extern fn lua_newuserdatauv(L: *State, sz: usize, nuvalue: c_int) ?*anyopaque;
pub extern fn lua_getmetatable(L: *State, objindex: c_int) c_int;
pub extern fn lua_getiuservalue(L: *State, idx: c_int, n: c_int) c_int;

pub extern fn lua_setglobal(L: *State, name: [*:0]const u8) void;
pub extern fn lua_settable(L: *State, idx: c_int) void;
pub extern fn lua_setfield(L: *State, idx: c_int, k: [*:0]const u8) void;
pub extern fn lua_seti(L: *State, idx: c_int, n: Integer) void;
pub extern fn lua_rawset(L: *State, idx: c_int) void;
pub extern fn lua_rawseti(L: *State, idx: c_int, n: Integer) void;
pub extern fn lua_rawsetp(L: *State, idx: c_int, p: ?*const anyopaque) void;
pub extern fn lua_setmetatable(L: *State, objindex: c_int) c_int;
pub extern fn lua_setiuservalue(L: *State, idx: c_int, n: c_int) c_int;

pub extern fn lua_callk(L: *State, nargs: c_int, nresults: c_int, ctx: KContext, k: ?KFunction) void;
pub extern fn lua_pcallk(L: *State, nargs: c_int, nresults: c_int, errfunc: c_int, ctx: KContext, k: ?KFunction) c_int;
pub extern fn lua_load(L: *State, reader: Reader, dt: ?*anyopaque, chunkname: ?[*:0]const u8, mode: ?[*:0]const u8) c_int;
pub extern fn lua_dump(L: *State, writer: Writer, data: ?*anyopaque, strip: c_int) c_int;

pub extern fn lua_yieldk(L: *State, nresults: c_int, ctx: KContext, k: ?KFunction) c_int;
pub extern fn lua_resume(L: *State, from: ?*State, narg: c_int, nres: *c_int) c_int;
pub extern fn lua_status(L: *State) c_int;
pub extern fn lua_isyieldable(L: *State) c_int;

pub extern fn lua_setwarnf(L: *State, f: ?WarnFunction, ud: ?*anyopaque) void;
pub extern fn lua_gc(L: *State, what: c_int, ...) c_int;
pub extern fn lua_next(L: *State, idx: c_int) c_int;
pub extern fn lua_concat(L: *State, n: c_int) void;
pub extern fn lua_len(L: *State, idx: c_int) void;
pub extern fn lua_stringtonumber(L: *State, s: [*:0]const u8) usize;
pub extern fn lua_toclose(L: *State, idx: c_int) void;
pub extern fn lua_closeslot(L: *State, idx: c_int) void;

pub extern fn lua_getstack(L: *State, level: c_int, ar: *Debug) c_int;
pub extern fn lua_getinfo(L: *State, what: [*:0]const u8, ar: *Debug) c_int;
pub extern fn lua_sethook(L: *State, func: ?Hook, mask: c_int, count: c_int) void;

// ------------------------------------------------------------------ lauxlib.h
pub extern fn luaL_getmetafield(L: *State, obj: c_int, e: [*:0]const u8) c_int;
pub extern fn luaL_callmeta(L: *State, obj: c_int, e: [*:0]const u8) c_int;
pub extern fn luaL_tolstring(L: *State, idx: c_int, len: ?*usize) [*]const u8;
pub extern fn luaL_checklstring(L: *State, arg: c_int, l: ?*usize) [*]const u8;
pub extern fn luaL_optlstring(L: *State, arg: c_int, def: ?[*:0]const u8, l: ?*usize) ?[*]const u8;
pub extern fn luaL_checknumber(L: *State, arg: c_int) Number;
pub extern fn luaL_optnumber(L: *State, arg: c_int, def: Number) Number;
pub extern fn luaL_checkinteger(L: *State, arg: c_int) Integer;
pub extern fn luaL_optinteger(L: *State, arg: c_int, def: Integer) Integer;
pub extern fn luaL_checkstack(L: *State, sz: c_int, msg: ?[*:0]const u8) void;
pub extern fn luaL_checktype(L: *State, arg: c_int, t: c_int) void;
pub extern fn luaL_checkany(L: *State, arg: c_int) void;
pub extern fn luaL_newmetatable(L: *State, tname: [*:0]const u8) c_int;
pub extern fn luaL_setmetatable(L: *State, tname: [*:0]const u8) void;
pub extern fn luaL_testudata(L: *State, ud: c_int, tname: [*:0]const u8) ?*anyopaque;
pub extern fn luaL_checkudata(L: *State, ud: c_int, tname: [*:0]const u8) *anyopaque;
pub extern fn luaL_where(L: *State, lvl: c_int) void;
pub extern fn luaL_ref(L: *State, t: c_int) c_int;
pub extern fn luaL_unref(L: *State, t: c_int, ref: c_int) void;
pub extern fn luaL_loadbufferx(L: *State, buff: [*]const u8, sz: usize, name: [*:0]const u8, mode: ?[*:0]const u8) c_int;
pub extern fn luaL_loadstring(L: *State, s: [*:0]const u8) c_int;
pub extern fn luaL_newstate() ?*State;
pub extern fn luaL_len(L: *State, idx: c_int) Integer;
pub extern fn luaL_setfuncs(L: *State, l: [*]const Reg, nup: c_int) void;
pub extern fn luaL_getsubtable(L: *State, idx: c_int, fname: [*:0]const u8) c_int;
pub extern fn luaL_traceback(L: *State, L1: *State, msg: ?[*:0]const u8, level: c_int) void;
pub extern fn luaL_requiref(L: *State, modname: [*:0]const u8, openf: CFunction, glb: c_int) void;
pub extern fn luaL_openlibs(L: *State) void;

// ------------------------------------------------------------------ error raising
// These return `int` in C (so wasm signatures match) but never return: they longjmp.
const raw = struct {
    extern fn lua_error(L: *State) c_int;
    extern fn luaL_error(L: *State, fmt: [*:0]const u8, ...) c_int;
    extern fn luaL_argerror(L: *State, arg: c_int, extramsg: [*:0]const u8) c_int;
    extern fn luaL_typeerror(L: *State, arg: c_int, tname: [*:0]const u8) c_int;
};
pub fn lua_error(L: *State) noreturn {
    _ = raw.lua_error(L);
    unreachable;
}
/// luaL_error(L, "%s", msg) — the only form used by the engine.
pub fn luaL_error(L: *State, comptime fmt: [*:0]const u8, msg: [*:0]const u8) noreturn {
    _ = raw.luaL_error(L, fmt, msg);
    unreachable;
}
pub fn luaL_argerror(L: *State, arg: c_int, extramsg: [*:0]const u8) noreturn {
    _ = raw.luaL_argerror(L, arg, extramsg);
    unreachable;
}
pub fn luaL_typeerror(L: *State, arg: c_int, tname: [*:0]const u8) noreturn {
    _ = raw.luaL_typeerror(L, arg, tname);
    unreachable;
}

// ------------------------------------------------------------------ macro equivalents
pub inline fn upvalueindex(i: c_int) c_int {
    return REGISTRYINDEX - i;
}
pub inline fn lua_pop(L: *State, n: c_int) void {
    lua_settop(L, -n - 1);
}
pub inline fn lua_newtable(L: *State) void {
    lua_createtable(L, 0, 0);
}
pub inline fn lua_pushcfunction(L: *State, f: CFunction) void {
    lua_pushcclosure(L, f, 0);
}
pub inline fn lua_insert(L: *State, idx: c_int) void {
    lua_rotate(L, idx, 1);
}
pub inline fn lua_remove(L: *State, idx: c_int) void {
    lua_rotate(L, idx, -1);
    lua_pop(L, 1);
}
pub inline fn lua_replace(L: *State, idx: c_int) void {
    lua_copy(L, -1, idx);
    lua_pop(L, 1);
}
pub inline fn lua_call(L: *State, nargs: c_int, nresults: c_int) void {
    lua_callk(L, nargs, nresults, 0, null);
}
pub inline fn lua_pcall(L: *State, nargs: c_int, nresults: c_int, errfunc: c_int) c_int {
    return lua_pcallk(L, nargs, nresults, errfunc, 0, null);
}
pub inline fn lua_yield(L: *State, nresults: c_int) c_int {
    return lua_yieldk(L, nresults, 0, null);
}
pub inline fn lua_isnil(L: *State, idx: c_int) bool {
    return lua_type(L, idx) == TNIL;
}
pub inline fn lua_isnoneornil(L: *State, idx: c_int) bool {
    return lua_type(L, idx) <= 0;
}
pub inline fn lua_istable(L: *State, idx: c_int) bool {
    return lua_type(L, idx) == TTABLE;
}
pub inline fn lua_isfunction(L: *State, idx: c_int) bool {
    return lua_type(L, idx) == TFUNCTION;
}
pub inline fn lua_pushglobaltable(L: *State) void {
    _ = lua_rawgeti(L, REGISTRYINDEX, RIDX_GLOBALS);
}
pub inline fn luaL_getmetatable(L: *State, name: [*:0]const u8) c_int {
    return lua_getfield(L, REGISTRYINDEX, name);
}
pub inline fn lua_newuserdata(L: *State, sz: usize) ?*anyopaque {
    return lua_newuserdatauv(L, sz, 1);
}
pub inline fn lua_getextraspace(L: *State) *?*anyopaque {
    return @ptrFromInt(@intFromPtr(L) - @sizeOf(?*anyopaque));
}
