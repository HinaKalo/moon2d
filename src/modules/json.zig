//! moon.json — JSON <-> Lua tables. Encoding sorts object keys so output is stable (diff-friendly
//! saves). JSON null decodes to `moon.json.null` inside arrays (keeps positions) and is dropped in objects.
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const lua_name = "json";

pub const lua_api = .{
    .encode = encode,
    .decode = decode,
    .read = readFile,
};

pub const lua_docs = .{
    .encode = .{ "value: any, pretty?: boolean", "string", "Encode tables/strings/numbers/booleans. Tables with keys 1..n become arrays; empty tables become {}." },
    .decode = .{ "text: string", "any", "Decode JSON. Object keys that spell an integer (\"12\", \"-3\") become integer keys, so tables with gaps round-trip. Raises an error with the position on invalid input." },
    .read = .{ "path: string", "any", "Read and decode a JSON game file." },
};

var null_sentinel: u8 = 0;

pub fn luaOpen(l: *c.State) void {
    c.lua_pushlightuserdata(l, &null_sentinel);
    c.lua_setfield(l, -2, "null");
}

// ---------------------------------------------------------------- encode
const Encoder = struct {
    l: *c.State,
    out: std.ArrayList(u8) = .empty,
    pretty: bool,
    depth: u32 = 0,

    fn indent(self: *Encoder) !void {
        if (!self.pretty) return;
        try self.out.append(engine.gpa, '\n');
        for (0..self.depth) |_| try self.out.appendSlice(engine.gpa, "  ");
    }

    fn string(self: *Encoder, s: []const u8) !void {
        const a = engine.gpa;
        try self.out.append(a, '"');
        for (s) |ch| switch (ch) {
            '"' => try self.out.appendSlice(a, "\\\""),
            '\\' => try self.out.appendSlice(a, "\\\\"),
            '\n' => try self.out.appendSlice(a, "\\n"),
            '\r' => try self.out.appendSlice(a, "\\r"),
            '\t' => try self.out.appendSlice(a, "\\t"),
            0...8, 11, 12, 14...0x1f => try self.out.print(a, "\\u{x:0>4}", .{ch}),
            else => try self.out.append(a, ch),
        };
        try self.out.append(a, '"');
    }

    fn value(self: *Encoder, idx: c_int) error{ OutOfMemory, Lua }!void {
        const l = self.l;
        const a = engine.gpa;
        switch (c.lua_type(l, idx)) {
            c.TNIL => try self.out.appendSlice(a, "null"),
            c.TBOOLEAN => try self.out.appendSlice(a, if (c.lua_toboolean(l, idx) != 0) "true" else "false"),
            c.TNUMBER => {
                if (c.lua_isinteger(l, idx) != 0) {
                    try self.out.print(a, "{d}", .{c.lua_tointegerx(l, idx, null)});
                } else {
                    const n = c.lua_tonumberx(l, idx, null);
                    if (std.math.isNan(n) or std.math.isInf(n)) return bind.fail("cannot encode {d} in JSON", .{n});
                    if (n == @floor(n) and @abs(n) < 1e15) {
                        try self.out.print(a, "{d}", .{@as(i64, @intFromFloat(n))});
                    } else try self.out.print(a, "{d}", .{n});
                }
            },
            c.TSTRING => try self.string(bind.toStr(l, idx).?),
            c.TLIGHTUSERDATA => {
                if (c.lua_touserdata(l, idx) == @as(?*anyopaque, @ptrCast(&null_sentinel))) {
                    try self.out.appendSlice(a, "null");
                } else return bind.fail("cannot encode userdata", .{});
            },
            c.TTABLE => try self.table(c.lua_absindex(l, idx)),
            else => return bind.fail("cannot encode a {s}", .{bind.typeName(l, idx)}),
        }
    }

    fn table(self: *Encoder, idx: c_int) !void {
        const l = self.l;
        const a = engine.gpa;
        if (self.depth > 100) return bind.fail("nesting too deep (cycle?)", .{});
        // array if keys are exactly 1..n
        const n = c.lua_rawlen(l, idx);
        var count: u64 = 0;
        var is_array = true;
        c.lua_pushnil(l);
        while (c.lua_next(l, idx) != 0) {
            count += 1;
            if (c.lua_type(l, -2) != c.TNUMBER or c.lua_isinteger(l, -2) == 0) is_array = false;
            c.lua_pop(l, 1);
        }
        if (count == 0) {
            try self.out.appendSlice(a, if (hasArrayMarker(l, idx)) "[]" else "{}");
            return;
        }
        if (is_array and count == n) {
            try self.out.append(a, '[');
            self.depth += 1;
            var i: c.Integer = 1;
            while (i <= n) : (i += 1) {
                if (i > 1) try self.out.append(a, ',');
                try self.indent();
                _ = c.lua_rawgeti(l, idx, i);
                try self.value(-1);
                c.lua_pop(l, 1);
            }
            self.depth -= 1;
            try self.indent();
            try self.out.append(a, ']');
            return;
        }
        // object: collect string keys and sort
        var keys: std.ArrayList([]const u8) = .empty;
        defer keys.deinit(a);
        c.lua_pushnil(l);
        while (c.lua_next(l, idx) != 0) {
            c.lua_pop(l, 1);
            switch (c.lua_type(l, -1)) {
                c.TSTRING => try keys.append(a, bind.toStr(l, -1).?),
                c.TNUMBER => {}, // handled below via tostring
                else => return bind.fail("object keys must be strings or numbers", .{}),
            }
        }
        // numeric keys in a mixed table are written as strings
        var numkeys: std.ArrayList([]u8) = .empty;
        defer {
            for (numkeys.items) |k| a.free(k);
            numkeys.deinit(a);
        }
        c.lua_pushnil(l);
        while (c.lua_next(l, idx) != 0) {
            c.lua_pop(l, 1);
            if (c.lua_type(l, -1) == c.TNUMBER) {
                const k = if (c.lua_isinteger(l, -1) != 0)
                    try std.fmt.allocPrint(a, "{d}", .{c.lua_tointegerx(l, -1, null)})
                else
                    try std.fmt.allocPrint(a, "{d}", .{c.lua_tonumberx(l, -1, null)});
                try numkeys.append(a, k);
                try keys.append(a, k);
            }
        }
        std.mem.sort([]const u8, keys.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        try self.out.append(a, '{');
        self.depth += 1;
        for (keys.items, 0..) |k, i| {
            if (i > 0) try self.out.append(a, ',');
            try self.indent();
            try self.string(k);
            try self.out.appendSlice(a, if (self.pretty) ": " else ":");
            // look the key up as string, then as number
            bind.pushStr(l, k);
            if (c.lua_rawget(l, idx) == c.TNIL) {
                c.lua_pop(l, 1);
                const num = std.fmt.parseFloat(f64, k) catch 0;
                if (num == @floor(num)) c.lua_pushinteger(l, @intFromFloat(num)) else c.lua_pushnumber(l, num);
                _ = c.lua_rawget(l, idx);
            }
            try self.value(-1);
            c.lua_pop(l, 1);
        }
        self.depth -= 1;
        try self.indent();
        try self.out.append(a, '}');
    }
};

/// A table with metatable field __jsontype = "array" encodes as [] when empty.
fn hasArrayMarker(l: *c.State, idx: c_int) bool {
    if (c.luaL_getmetafield(l, idx, "__jsontype") == c.TNIL) return false;
    defer c.lua_pop(l, 1);
    const s = bind.toStr(l, -1) orelse return false;
    return std.mem.eql(u8, s, "array");
}

/// Encode the value at `idx` as compact JSON into a new buffer (the caller frees it).
pub fn encodeOwned(l: *c.State, idx: c_int) ![]u8 {
    var e: Encoder = .{ .l = l, .pretty = false };
    errdefer e.out.deinit(engine.gpa);
    try e.value(c.lua_absindex(l, idx));
    return e.out.toOwnedSlice(engine.gpa);
}

fn encode(l: *c.State, v: bind.Any, pretty: ?bool) !bind.Pushed {
    var e: Encoder = .{ .l = l, .pretty = pretty orelse false };
    defer e.out.deinit(engine.gpa);
    try e.value(v.idx);
    bind.pushStr(l, e.out.items);
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- decode
fn pushNumber(l: *c.State, s: []const u8) void {
    if (std.fmt.parseInt(i64, s, 10)) |i| {
        c.lua_pushinteger(l, i);
    } else |_| {
        c.lua_pushnumber(l, std.fmt.parseFloat(f64, s) catch 0);
    }
}

const DecodeError = error{ Lua, OutOfMemory };

/// The integer a key spells in canonical form (what the encoder writes for an integer key).
fn canonicalInt(s: []const u8) ?i64 {
    if (s.len == 0 or s.len > 19) return null;
    const digits = if (s[0] == '-') s[1..] else s;
    if (digits.len == 0) return null;
    if (digits.len > 1 and digits[0] == '0') return null;
    if (std.mem.eql(u8, s, "-0")) return null;
    for (digits) |ch| if (ch < '0' or ch > '9') return null;
    return std.fmt.parseInt(i64, s, 10) catch null;
}

fn decodeValue(l: *c.State, sc: *std.json.Scanner, arena: std.mem.Allocator, tok: std.json.Token, depth: u32) DecodeError!void {
    if (depth > 200) return bind.fail("JSON nested too deeply", .{});
    switch (tok) {
        .null => c.lua_pushlightuserdata(l, &null_sentinel),
        .true => c.lua_pushboolean(l, 1),
        .false => c.lua_pushboolean(l, 0),
        .number, .allocated_number => |s| pushNumber(l, s),
        .string, .allocated_string => |s| bind.pushStr(l, s),
        .array_begin => {
            c.luaL_checkstack(l, 4, "json");
            c.lua_newtable(l);
            var i: c.Integer = 1;
            while (true) {
                const t = sc.nextAlloc(arena, .alloc_if_needed) catch return bind.fail("invalid JSON near byte {d}", .{sc.cursor});
                if (t == .array_end) break;
                try decodeValue(l, sc, arena, t, depth + 1);
                c.lua_rawseti(l, -2, i);
                i += 1;
            }
        },
        .object_begin => {
            c.luaL_checkstack(l, 4, "json");
            c.lua_newtable(l);
            while (true) {
                const kt = sc.nextAlloc(arena, .alloc_if_needed) catch return bind.fail("invalid JSON near byte {d}", .{sc.cursor});
                if (kt == .object_end) break;
                const key = switch (kt) {
                    .string, .allocated_string => |s| s,
                    else => return bind.fail("invalid JSON object key near byte {d}", .{sc.cursor}),
                };
                // integer keys of Lua tables with gaps are written as strings: read them back as
                // integers so encode/decode round-trips ("12" -> 12; "012", "1.0", "+1" stay strings)
                if (canonicalInt(key)) |ik| c.lua_pushinteger(l, ik) else bind.pushStr(l, key);
                const vt = sc.nextAlloc(arena, .alloc_if_needed) catch return bind.fail("invalid JSON near byte {d}", .{sc.cursor});
                try decodeValue(l, sc, arena, vt, depth + 1);
                if (vt == .null) {
                    c.lua_pop(l, 2); // drop key and null in objects
                } else c.lua_rawset(l, -3);
            }
        },
        else => return bind.fail("unexpected JSON token near byte {d}", .{sc.cursor}),
    }
}

pub fn decodeInto(l: *c.State, text: []const u8) DecodeError!void {
    var arena_state = std.heap.ArenaAllocator.init(engine.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var sc = std.json.Scanner.initCompleteInput(arena, text);
    const t = sc.nextAlloc(arena, .alloc_if_needed) catch return bind.fail("invalid JSON near byte {d}", .{sc.cursor});
    if (t == .end_of_document) return bind.fail("empty JSON document", .{});
    try decodeValue(l, &sc, arena, t, 0);
    const end = sc.next() catch return bind.fail("trailing data after JSON value (byte {d})", .{sc.cursor});
    if (end != .end_of_document) return bind.fail("trailing data after JSON value (byte {d})", .{sc.cursor});
}

fn decode(l: *c.State, text: []const u8) !bind.Pushed {
    try decodeInto(l, text);
    return .{ .n = 1 };
}

fn readFile(l: *c.State, path: []const u8) !bind.Pushed {
    const data = engine.vfs.read(path) catch |e| return bind.fail("cannot read '{s}' ({s})", .{ path, @errorName(e) });
    defer engine.gpa.free(data);
    decodeInto(l, data) catch |e| {
        if (e == error.Lua) return bind.fail("{s}: invalid JSON", .{path});
        return e;
    };
    return .{ .n = 1 };
}
