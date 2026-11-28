//! moon.pack — Lua values as compact, deterministic bytes, and the structural helpers the world
//! model is built on (saves, network snapshots and deltas, rollback, undo).
//!
//! The encoding is a MessagePack subset, so other tools can read it:
//!   nil, booleans, integers (smallest int form), floats (always float64, so 1 and 1.0 stay
//!   distinct), strings (any bytes), arrays (tables whose keys are exactly 1..n) and maps.
//! Map keys are written in a fixed order (integers, then floats, then strings, then false, true),
//! so equal tables always produce equal bytes: comparing encodings is a valid change test, and
//! `hash` is stable across runs and targets. Metatables are not encoded. Functions, userdata and
//! threads raise an error, or are dropped with `{ skip = true }`.
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const zflate = @import("../core/zflate.zig");

pub const lua_name = "pack";

pub const lua_api = .{
    .encode = encode,
    .decode = decode,
    .hash = hash,
    .equal = equal,
    .copy = copy,
    .diff = diff,
    .patch = patch,
    .base64 = base64Encode,
    .unbase64 = base64Decode,
    .deflate = deflateFn,
    .inflate = inflateFn,
};

pub const lua_docs = .{
    .encode = .{ "value: any, opts?: {skip?: boolean}", "string", "Encode a value as deterministic MessagePack bytes (map keys sorted, floats kept apart from integers). `skip` drops functions/userdata instead of raising." },
    .decode = .{ "bytes: string", "any", "Decode bytes from `encode` (any MessagePack without extension types). Raises on malformed input." },
    .hash = .{ "value: any, opts?: {skip?: boolean}", "integer", "Stable 64-bit hash of a value's encoding (same on every run and target)." },
    .equal = .{ "a: any, b: any", "boolean", "Deep equality of plain data: tables compared by content, 1 and 1.0 are different." },
    .copy = .{ "value: any", "any", "Deep copy of a table (metatables are kept, nested tables copied). Other values are returned as is." },
    .diff = .{ "old: table, new: table", "table?", "Changes that turn `old` into `new`: {set = {k = v}, del = {k...}, sub = {k = nested diff}}, or nil when equal. Values in `set` are shared with `new`." },
    .patch = .{ "target: table, diff: table", "table", "Apply a diff from `diff` to `target` in place (set values are copied) and return it." },
    .base64 = .{ "bytes: string", "string", "Standard base64 (with padding): binary data inside JSON saves and text protocols." },
    .unbase64 = .{ "text: string", "string", "Decode standard base64. Raises on malformed input." },
    .deflate = .{ "bytes: string, level?: integer", "string", "Compress bytes as a raw deflate stream (RFC 1951; level 1 fastest .. 9 smallest, default 6). Saves and big payloads; network messages are compressed natively (moon.net.configure compress)." },
    .inflate = .{ "bytes: string, max?: integer", "string", "Decompress a raw deflate stream. Raises on malformed input or when the result would exceed `max` bytes (default 256 MB)." },
};

const inflate_default_max: usize = 256 * 1024 * 1024;

fn deflateFn(l: *c.State, bytes: []const u8, level: ?i64) Error!bind.Pushed {
    const lv: u8 = @intCast(std.math.clamp(level orelse 6, 1, 9));
    const out = zflate.deflate(engine.gpa, bytes, lv) catch return error.OutOfMemory;
    defer engine.gpa.free(out);
    bind.pushStr(l, out);
    return .{ .n = 1 };
}

fn inflateFn(l: *c.State, bytes: []const u8, max: ?i64) Error!bind.Pushed {
    const limit: usize = if (max) |m| @intCast(@max(0, m)) else inflate_default_max;
    const out = zflate.inflate(engine.gpa, bytes, limit) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLarge => return bind.fail("inflate: data is larger than {d} bytes", .{limit}),
        error.Corrupt => return bind.fail("inflate: malformed deflate data", .{}),
    };
    defer engine.gpa.free(out);
    bind.pushStr(l, out);
    return .{ .n = 1 };
}

fn base64Encode(l: *c.State, bytes: []const u8) Error!bind.Pushed {
    const enc = std.base64.standard.Encoder;
    const buf = try engine.gpa.alloc(u8, enc.calcSize(bytes.len));
    defer engine.gpa.free(buf);
    bind.pushStr(l, enc.encode(buf, bytes));
    return .{ .n = 1 };
}

fn base64Decode(l: *c.State, text: []const u8) Error!bind.Pushed {
    const dec = std.base64.standard.Decoder;
    const n = dec.calcSizeForSlice(text) catch return bind.fail("invalid base64", .{});
    const buf = try engine.gpa.alloc(u8, n);
    defer engine.gpa.free(buf);
    dec.decode(buf, text) catch return bind.fail("invalid base64", .{});
    bind.pushStr(l, buf);
    return .{ .n = 1 };
}

const max_depth = 100;

const Error = error{ Lua, OutOfMemory };

// Scratch buffers kept between calls (one set per thread: every VM thread encodes on its own).
threadlocal var out_buf: std.ArrayList(u8) = .empty;
threadlocal var key_buf: std.ArrayList(Key) = .empty;

pub fn luaClose(l: *c.State) void {
    _ = l;
    out_buf.deinit(engine.gpa);
    out_buf = .empty;
    key_buf.deinit(engine.gpa);
    key_buf = .empty;
}

// ---------------------------------------------------------------- keys

const Key = struct {
    kind: Kind,
    int: i64 = 0,
    num: f64 = 0,
    str: []const u8 = "",

    const Kind = enum(u8) { int, float, string, false_, true_ };

    fn lessThan(_: void, a: Key, b: Key) bool {
        if (a.kind != b.kind) return @intFromEnum(a.kind) < @intFromEnum(b.kind);
        return switch (a.kind) {
            .int => a.int < b.int,
            .float => a.num < b.num,
            .string => std.mem.lessThan(u8, a.str, b.str),
            .false_, .true_ => false,
        };
    }

    /// The key at `idx`, or null for a key type that cannot be encoded (tables, functions...).
    fn read(l: *c.State, idx: c_int) ?Key {
        return switch (c.lua_type(l, idx)) {
            c.TNUMBER => if (c.lua_isinteger(l, idx) != 0)
                .{ .kind = .int, .int = c.lua_tointegerx(l, idx, null) }
            else
                .{ .kind = .float, .num = c.lua_tonumberx(l, idx, null) },
            c.TSTRING => .{ .kind = .string, .str = bind.toStr(l, idx).? },
            c.TBOOLEAN => .{ .kind = if (c.lua_toboolean(l, idx) != 0) .true_ else .false_ },
            else => null,
        };
    }

    fn push(self: Key, l: *c.State) void {
        switch (self.kind) {
            .int => c.lua_pushinteger(l, self.int),
            .float => c.lua_pushnumber(l, self.num),
            .string => bind.pushStr(l, self.str),
            .false_ => c.lua_pushboolean(l, 0),
            .true_ => c.lua_pushboolean(l, 1),
        }
    }
};

fn plainType(t: c_int) bool {
    return switch (t) {
        c.TNIL, c.TBOOLEAN, c.TNUMBER, c.TSTRING, c.TTABLE => true,
        else => false,
    };
}

// ---------------------------------------------------------------- encode

const Encoder = struct {
    l: *c.State,
    skip: bool,

    fn byte(_: *Encoder, b: u8) Error!void {
        try out_buf.append(engine.gpa, b);
    }

    fn bytes(_: *Encoder, s: []const u8) Error!void {
        try out_buf.appendSlice(engine.gpa, s);
    }

    fn be(self: *Encoder, comptime T: type, v: T) Error!void {
        var b: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &b, v, .big);
        try self.bytes(&b);
    }

    fn int(self: *Encoder, v: i64) Error!void {
        if (v >= 0 and v <= 0x7f) return self.byte(@intCast(v));
        if (v >= -32 and v < 0) return self.byte(@bitCast(@as(i8, @intCast(v))));
        if (v >= std.math.minInt(i8) and v <= std.math.maxInt(i8)) {
            try self.byte(0xd0);
            return self.be(i8, @intCast(v));
        }
        if (v >= std.math.minInt(i16) and v <= std.math.maxInt(i16)) {
            try self.byte(0xd1);
            return self.be(i16, @intCast(v));
        }
        if (v >= std.math.minInt(i32) and v <= std.math.maxInt(i32)) {
            try self.byte(0xd2);
            return self.be(i32, @intCast(v));
        }
        try self.byte(0xd3);
        try self.be(i64, v);
    }

    fn float(self: *Encoder, v: f64) Error!void {
        try self.byte(0xcb);
        try self.be(u64, @bitCast(v));
    }

    fn string(self: *Encoder, s: []const u8) Error!void {
        if (s.len < 32) {
            try self.byte(0xa0 | @as(u8, @intCast(s.len)));
        } else if (s.len <= 0xff) {
            try self.byte(0xd9);
            try self.byte(@intCast(s.len));
        } else if (s.len <= 0xffff) {
            try self.byte(0xda);
            try self.be(u16, @intCast(s.len));
        } else {
            if (s.len > 0xffff_ffff) return bind.fail("pack: string too long", .{});
            try self.byte(0xdb);
            try self.be(u32, @intCast(s.len));
        }
        try self.bytes(s);
    }

    fn header(self: *Encoder, n: usize, fix: u8, b16: u8, b32: u8) Error!void {
        if (n < 16) return self.byte(fix | @as(u8, @intCast(n)));
        if (n <= 0xffff) {
            try self.byte(b16);
            return self.be(u16, @intCast(n));
        }
        if (n > 0xffff_ffff) return bind.fail("pack: table too large", .{});
        try self.byte(b32);
        try self.be(u32, @intCast(n));
    }

    fn key(self: *Encoder, k: Key) Error!void {
        switch (k.kind) {
            .int => try self.int(k.int),
            .float => try self.float(k.num),
            .string => try self.string(k.str),
            .false_ => try self.byte(0xc2),
            .true_ => try self.byte(0xc3),
        }
    }

    /// Encode the value at absolute index `idx`.
    fn value(self: *Encoder, idx: c_int, depth: u32) Error!void {
        const l = self.l;
        switch (c.lua_type(l, idx)) {
            c.TNIL => try self.byte(0xc0),
            c.TBOOLEAN => try self.byte(if (c.lua_toboolean(l, idx) != 0) 0xc3 else 0xc2),
            c.TNUMBER => if (c.lua_isinteger(l, idx) != 0)
                try self.int(c.lua_tointegerx(l, idx, null))
            else
                try self.float(c.lua_tonumberx(l, idx, null)),
            c.TSTRING => try self.string(bind.toStr(l, idx).?),
            c.TTABLE => try self.table(idx, depth),
            else => {
                if (self.skip) return self.byte(0xc0);
                return bind.fail("pack: cannot encode a {s}", .{bind.typeName(l, idx)});
            },
        }
    }

    fn table(self: *Encoder, idx: c_int, depth: u32) Error!void {
        const l = self.l;
        if (depth >= max_depth) return bind.fail("pack: tables nested deeper than {d} (cycle?)", .{max_depth});
        if (c.lua_checkstack(l, 4) == 0) return bind.fail("pack: Lua stack overflow", .{});

        // collect the keys (and check whether this is an array 1..n)
        const start = key_buf.items.len;
        defer key_buf.shrinkRetainingCapacity(start);
        const n = c.lua_rawlen(l, idx);
        var all_ints_in_range = true;
        var count: u64 = 0;
        c.lua_pushnil(l);
        while (c.lua_next(l, idx) != 0) {
            defer c.lua_pop(l, 1);
            count += 1;
            const k = Key.read(l, -2) orelse {
                if (self.skip) continue;
                return bind.fail("pack: cannot encode a table key of type {s}", .{bind.typeName(l, -2)});
            };
            if (k.kind != .int or k.int < 1 or k.int > n) all_ints_in_range = false;
            if (self.skip and !plainType(c.lua_type(l, -1))) continue; // dropped map entry
            try key_buf.append(engine.gpa, k);
        }

        if (count > 0 and count == n and all_ints_in_range) {
            if (n > 0xffff_ffff) return bind.fail("pack: table too large", .{});
            try self.header(@intCast(n), 0x90, 0xdc, 0xdd);
            var i: c.Integer = 1;
            while (i <= n) : (i += 1) {
                _ = c.lua_rawgeti(l, idx, i);
                defer c.lua_pop(l, 1);
                try self.value(c.lua_gettop(l), depth + 1);
            }
            return;
        }

        const end = key_buf.items.len;
        std.mem.sort(Key, key_buf.items[start..end], {}, Key.lessThan);
        try self.header(end - start, 0x80, 0xde, 0xdf);
        var i = start;
        while (i < end) : (i += 1) {
            const k = key_buf.items[i]; // re-read: nested tables may grow (move) the buffer
            try self.key(k);
            k.push(l);
            _ = c.lua_rawget(l, idx);
            defer c.lua_pop(l, 1);
            try self.value(c.lua_gettop(l), depth + 1);
        }
    }
};

/// Encode the value at `idx` into the thread's scratch buffer and return the bytes (valid until
/// the next encode on this thread).
pub fn encodeToBuffer(l: *c.State, idx: c_int, skip: bool) Error![]const u8 {
    out_buf.clearRetainingCapacity();
    var e: Encoder = .{ .l = l, .skip = skip };
    try e.value(c.lua_absindex(l, idx), 0);
    return out_buf.items;
}

fn skipOpt(l: *c.State, opts: ?bind.Table) bool {
    const o = opts orelse return false;
    return bind.fieldBool(l, o.idx, "skip", false);
}

fn encode(l: *c.State, v: bind.Any, opts: ?bind.Table) Error!bind.Pushed {
    const bytes = try encodeToBuffer(l, v.idx, skipOpt(l, opts));
    bind.pushStr(l, bytes);
    return .{ .n = 1 };
}

pub fn hashBytes(bytes: []const u8) i64 {
    return @bitCast(std.hash.Wyhash.hash(0x6d6f6f6e, bytes));
}

fn hash(l: *c.State, v: bind.Any, opts: ?bind.Table) Error!i64 {
    return hashBytes(try encodeToBuffer(l, v.idx, skipOpt(l, opts)));
}

// ---------------------------------------------------------------- decode

const Decoder = struct {
    l: *c.State,
    data: []const u8,
    pos: usize = 0,

    fn need(self: *Decoder, n: usize) Error![]const u8 {
        if (self.data.len - self.pos < n) return bind.fail("pack: truncated data at byte {d}", .{self.pos});
        const s = self.data[self.pos .. self.pos + n];
        self.pos += n;
        return s;
    }

    fn be(self: *Decoder, comptime T: type) Error!T {
        const s = try self.need(@sizeOf(T));
        return std.mem.readInt(T, s[0..@sizeOf(T)], .big);
    }

    fn str(self: *Decoder, n: usize) Error!void {
        const s = try self.need(n);
        bind.pushStr(self.l, s);
    }

    /// Decode one value and push it.
    fn value(self: *Decoder, depth: u32) Error!void {
        const l = self.l;
        if (depth >= max_depth) return bind.fail("pack: data nested deeper than {d}", .{max_depth});
        if (c.lua_checkstack(l, 4) == 0) return bind.fail("pack: Lua stack overflow", .{});
        const t = (try self.need(1))[0];
        switch (t) {
            0x00...0x7f => c.lua_pushinteger(l, t),
            0xe0...0xff => c.lua_pushinteger(l, @as(i8, @bitCast(t))),
            0xa0...0xbf => try self.str(t & 0x1f),
            0x90...0x9f => try self.array(t & 0x0f, depth),
            0x80...0x8f => try self.map(t & 0x0f, depth),
            0xc0 => c.lua_pushnil(l),
            0xc2 => c.lua_pushboolean(l, 0),
            0xc3 => c.lua_pushboolean(l, 1),
            0xc4, 0xd9 => try self.str(try self.be(u8)),
            0xc5, 0xda => try self.str(try self.be(u16)),
            0xc6, 0xdb => try self.str(try self.be(u32)),
            0xca => c.lua_pushnumber(l, @as(f32, @bitCast(try self.be(u32)))),
            0xcb => c.lua_pushnumber(l, @bitCast(try self.be(u64))),
            0xcc => c.lua_pushinteger(l, try self.be(u8)),
            0xcd => c.lua_pushinteger(l, try self.be(u16)),
            0xce => c.lua_pushinteger(l, try self.be(u32)),
            0xcf => c.lua_pushinteger(l, @bitCast(try self.be(u64))),
            0xd0 => c.lua_pushinteger(l, try self.be(i8)),
            0xd1 => c.lua_pushinteger(l, try self.be(i16)),
            0xd2 => c.lua_pushinteger(l, try self.be(i32)),
            0xd3 => c.lua_pushinteger(l, try self.be(i64)),
            0xdc => try self.array(try self.be(u16), depth),
            0xdd => try self.array(try self.be(u32), depth),
            0xde => try self.map(try self.be(u16), depth),
            0xdf => try self.map(try self.be(u32), depth),
            else => return bind.fail("pack: unsupported type byte 0x{x:0>2} at byte {d}", .{ t, self.pos - 1 }),
        }
    }

    fn array(self: *Decoder, n: usize, depth: u32) Error!void {
        const l = self.l;
        // every element takes at least one byte: reject absurd counts before allocating
        if (n > self.data.len - self.pos) return bind.fail("pack: truncated array at byte {d}", .{self.pos});
        c.lua_createtable(l, @intCast(n), 0);
        const t = c.lua_gettop(l);
        for (0..n) |i| {
            try self.value(depth + 1);
            c.lua_rawseti(l, t, @intCast(i + 1));
        }
    }

    fn map(self: *Decoder, n: usize, depth: u32) Error!void {
        const l = self.l;
        if (n > (self.data.len - self.pos) / 2) return bind.fail("pack: truncated map at byte {d}", .{self.pos});
        c.lua_createtable(l, 0, @intCast(n));
        const t = c.lua_gettop(l);
        for (0..n) |_| {
            const at = self.pos;
            try self.value(depth + 1);
            const kt = c.lua_type(l, -1);
            if (kt == c.TNIL or (kt == c.TNUMBER and c.lua_isinteger(l, -1) == 0 and std.math.isNan(c.lua_tonumberx(l, -1, null)))) {
                return bind.fail("pack: invalid map key at byte {d}", .{at});
            }
            try self.value(depth + 1);
            c.lua_rawset(l, t);
        }
    }
};

/// Decode `bytes` and push the value.
pub fn decodeBytes(l: *c.State, bytes: []const u8) Error!void {
    var d: Decoder = .{ .l = l, .data = bytes };
    const top = c.lua_gettop(l);
    d.value(0) catch |e| {
        c.lua_settop(l, top);
        return e;
    };
    if (d.pos != bytes.len) {
        c.lua_settop(l, top);
        return bind.fail("pack: {d} trailing bytes after the value", .{bytes.len - d.pos});
    }
}

fn decode(l: *c.State, bytes: []const u8) Error!bind.Pushed {
    try decodeBytes(l, bytes);
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- equal / copy

/// Plain-data equality of two non-table values (1 and 1.0 differ).
fn sameScalar(l: *c.State, a: c_int, b: c_int) bool {
    const ta = c.lua_type(l, a);
    if (ta != c.lua_type(l, b)) return false;
    if (ta == c.TNUMBER and (c.lua_isinteger(l, a) != 0) != (c.lua_isinteger(l, b) != 0)) return false;
    return c.lua_rawequal(l, a, b) != 0;
}

fn deepEqual(l: *c.State, a: c_int, b: c_int, depth: u32) Error!bool {
    const ta = c.lua_type(l, a);
    if (ta != c.TTABLE or c.lua_type(l, b) != c.TTABLE) return sameScalar(l, a, b);
    if (c.lua_rawequal(l, a, b) != 0) return true;
    if (depth >= max_depth) return bind.fail("pack.equal: tables nested deeper than {d} (cycle?)", .{max_depth});
    if (c.lua_checkstack(l, 6) == 0) return bind.fail("pack: Lua stack overflow", .{});
    var count_a: u64 = 0;
    c.lua_pushnil(l);
    while (c.lua_next(l, a) != 0) {
        count_a += 1;
        c.lua_pushvalue(l, -2);
        _ = c.lua_rawget(l, b);
        const top = c.lua_gettop(l);
        const same = try deepEqual(l, top - 1, top, depth + 1);
        c.lua_pop(l, 2);
        if (!same) {
            c.lua_pop(l, 1); // key
            return false;
        }
    }
    var count_b: u64 = 0;
    c.lua_pushnil(l);
    while (c.lua_next(l, b) != 0) {
        count_b += 1;
        c.lua_pop(l, 1);
    }
    return count_a == count_b;
}

fn equal(l: *c.State, a: bind.Any, b: bind.Any) Error!bool {
    return deepEqual(l, c.lua_absindex(l, a.idx), c.lua_absindex(l, b.idx), 0);
}

/// Push a deep copy of the value at absolute index `idx`.
fn deepCopy(l: *c.State, idx: c_int, depth: u32) Error!void {
    if (c.lua_type(l, idx) != c.TTABLE) {
        c.lua_pushvalue(l, idx);
        return;
    }
    if (depth >= max_depth) return bind.fail("pack.copy: tables nested deeper than {d} (cycle?)", .{max_depth});
    if (c.lua_checkstack(l, 6) == 0) return bind.fail("pack: Lua stack overflow", .{});
    c.lua_createtable(l, @intCast(@min(c.lua_rawlen(l, idx), std.math.maxInt(c_int))), 0);
    const dst = c.lua_gettop(l);
    c.lua_pushnil(l);
    while (c.lua_next(l, idx) != 0) {
        c.lua_pushvalue(l, -2);
        try deepCopy(l, c.lua_gettop(l) - 1, depth + 1);
        c.lua_rawset(l, dst);
        c.lua_pop(l, 1);
    }
    if (c.lua_getmetatable(l, idx) != 0) _ = c.lua_setmetatable(l, dst);
}

fn copy(l: *c.State, v: bind.Any) Error!bind.Pushed {
    try deepCopy(l, c.lua_absindex(l, v.idx), 0);
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- diff / patch

/// Field `name` of the patch at `p`, created on first use; pushes it.
fn subTable(l: *c.State, p: c_int, name: [:0]const u8) void {
    if (c.lua_getfield(l, p, name) == c.TTABLE) return;
    c.lua_pop(l, 1);
    c.lua_newtable(l);
    c.lua_pushvalue(l, -1);
    c.lua_setfield(l, p, name);
}

/// Pushes the diff from table `a` to table `b` and returns true, or pushes nothing and returns false.
fn diffTables(l: *c.State, a: c_int, b: c_int, depth: u32) Error!bool {
    if (depth >= max_depth) return bind.fail("pack.diff: tables nested deeper than {d} (cycle?)", .{max_depth});
    if (c.lua_checkstack(l, 8) == 0) return bind.fail("pack: Lua stack overflow", .{});
    c.lua_newtable(l);
    const p = c.lua_gettop(l);
    var changed = false;

    c.lua_pushnil(l);
    while (c.lua_next(l, b) != 0) {
        // stack: key, vb
        c.lua_pushvalue(l, -2);
        _ = c.lua_rawget(l, a); // key, vb, va
        const vb = c.lua_gettop(l) - 1;
        const va = vb + 1;
        if (c.lua_type(l, va) == c.TTABLE and c.lua_type(l, vb) == c.TTABLE) {
            if (try diffTables(l, va, vb, depth + 1)) { // key, vb, va, sub
                subTable(l, p, "sub");
                c.lua_pushvalue(l, vb - 1);
                c.lua_pushvalue(l, -3);
                c.lua_rawset(l, -3);
                c.lua_pop(l, 2);
                changed = true;
            }
        } else if (c.lua_type(l, va) == c.TNIL or !sameScalar(l, va, vb) or c.lua_type(l, vb) == c.TTABLE) {
            subTable(l, p, "set");
            c.lua_pushvalue(l, vb - 1);
            c.lua_pushvalue(l, vb);
            c.lua_rawset(l, -3);
            c.lua_pop(l, 1);
            changed = true;
        }
        c.lua_pop(l, 2); // va, vb
    }

    var ndel: c.Integer = 0;
    c.lua_pushnil(l);
    while (c.lua_next(l, a) != 0) {
        c.lua_pop(l, 1);
        c.lua_pushvalue(l, -1);
        if (c.lua_rawget(l, b) == c.TNIL) {
            c.lua_pop(l, 1);
            subTable(l, p, "del");
            ndel += 1;
            c.lua_pushvalue(l, -2);
            c.lua_rawseti(l, -2, ndel);
            c.lua_pop(l, 1);
            changed = true;
        } else c.lua_pop(l, 1);
    }

    if (!changed) c.lua_pop(l, 1);
    return changed;
}

fn diff(l: *c.State, a: bind.Table, b: bind.Table) Error!bind.Pushed {
    if (!try diffTables(l, c.lua_absindex(l, a.idx), c.lua_absindex(l, b.idx), 0)) c.lua_pushnil(l);
    return .{ .n = 1 };
}

fn applyPatch(l: *c.State, t: c_int, p: c_int, depth: u32) Error!void {
    if (depth >= max_depth) return bind.fail("pack.patch: diff nested deeper than {d}", .{max_depth});
    if (c.lua_checkstack(l, 8) == 0) return bind.fail("pack: Lua stack overflow", .{});
    switch (c.lua_getfield(l, p, "del")) {
        c.TNIL => {},
        c.TTABLE => {
            const del = c.lua_gettop(l);
            var i: c.Integer = 1;
            while (c.lua_rawgeti(l, del, i) != c.TNIL) : (i += 1) {
                c.lua_pushnil(l);
                c.lua_rawset(l, t);
            }
            c.lua_pop(l, 1);
        },
        else => return bind.fail("pack.patch: 'del' must be a list", .{}),
    }
    c.lua_pop(l, 1);
    switch (c.lua_getfield(l, p, "set")) {
        c.TNIL => {},
        c.TTABLE => {
            const set = c.lua_gettop(l);
            c.lua_pushnil(l);
            while (c.lua_next(l, set) != 0) {
                c.lua_pushvalue(l, -2);
                try deepCopy(l, c.lua_gettop(l) - 1, 0);
                c.lua_rawset(l, t);
                c.lua_pop(l, 1);
            }
        },
        else => return bind.fail("pack.patch: 'set' must be a table", .{}),
    }
    c.lua_pop(l, 1);
    switch (c.lua_getfield(l, p, "sub")) {
        c.TNIL => {},
        c.TTABLE => {
            const sub = c.lua_gettop(l);
            c.lua_pushnil(l);
            while (c.lua_next(l, sub) != 0) {
                // key, subpatch
                if (c.lua_type(l, -1) != c.TTABLE) return bind.fail("pack.patch: 'sub' entries must be diffs", .{});
                c.lua_pushvalue(l, -2);
                if (c.lua_rawget(l, t) != c.TTABLE) {
                    c.lua_pop(l, 1);
                    c.lua_newtable(l);
                    c.lua_pushvalue(l, -3);
                    c.lua_pushvalue(l, -2);
                    c.lua_rawset(l, t);
                }
                const top = c.lua_gettop(l);
                try applyPatch(l, top, top - 1, depth + 1);
                c.lua_pop(l, 2);
            }
        },
        else => return bind.fail("pack.patch: 'sub' must be a table", .{}),
    }
    c.lua_pop(l, 1);
}

fn patch(l: *c.State, t: bind.Table, p: bind.Table) Error!bind.Pushed {
    const ti = c.lua_absindex(l, t.idx);
    try applyPatch(l, ti, c.lua_absindex(l, p.idx), 0);
    c.lua_pushvalue(l, ti);
    return .{ .n = 1 };
}
