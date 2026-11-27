//! moon.db — SQLite databases for servers (and desktop tools): prepared statements with bound
//! parameters, rows as Lua tables, transactions.
//!
//!   local db = moon.db.open("game.db")            -- relative paths live in the save directory
//!   db:exec("CREATE TABLE IF NOT EXISTS scores (name TEXT, score INTEGER)")
//!   db:exec("INSERT INTO scores VALUES (?, ?)", { "ada", 120 })
//!   for _, row in ipairs(db:query("SELECT * FROM scores WHERE score > :min", { min = 100 })) do ... end
//!   db:transaction(function() ... end)              -- commits, or rolls back on error
//!
//! Parameters: a list for `?` placeholders, or a table keyed by name for `:name` / `@name` / `$name`.
//! Values: nil, booleans (0/1), integers, numbers, strings. Columns come back as integers, numbers,
//! strings (text and blobs) or are absent (NULL). Not available in the web build.
const std = @import("std");
const builtin = @import("builtin");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const sq = @import("sqlite_c.zig");

pub const lua_name = "db";
pub const lua_types = .{Db};

pub const lua_api = .{
    .open = open,
    .available = available,
};

pub const lua_docs = .{
    .open = .{ "path: string", "moon.Db", "Open (or create) an SQLite database. Relative paths are inside the save directory; ':memory:' is a private in-memory database. WAL mode, foreign keys on." },
    .available = .{ "", "boolean", "Whether this build has SQLite (desktop and server builds do, the web build does not)." },
};

const has_sqlite = !engine.is_web;

pub const Db = struct {
    pub const lua_meta = "moon.Db";
    handle: ?*sq.sqlite3,

    pub const lua_methods = .{
        .exec = exec,
        .query = query,
        .one = one,
        .value = value,
        .transaction = transaction,
        .close = closeDb,
    };
    pub const lua_docs = .{
        .exec = .{ "sql: string, params?: table", "integer, integer", "Run a statement; returns rows changed and the last inserted rowid. Without params the text may hold several statements." },
        .query = .{ "sql: string, params?: table", "table[]", "All result rows, each a table keyed by column name." },
        .one = .{ "sql: string, params?: table", "table?", "The first result row, or nil." },
        .value = .{ "sql: string, params?: table", "any", "The first column of the first row, or nil." },
        .transaction = .{ "fn: function", "any", "Run fn inside BEGIN/COMMIT; an error rolls back and is raised again. Returns fn's first result." },
        .close = .{ "", "", "Close the database (also happens when it is garbage collected)." },
    };

    pub fn luaGc(self: *Db) void {
        if (comptime has_sqlite) {
            if (self.handle) |h| _ = sq.sqlite3_close_v2(h);
        }
        self.handle = null;
    }

    fn db(self: *Db) !*sq.sqlite3 {
        return self.handle orelse bind.fail("moon.db: the database is closed", .{});
    }

    fn exec(l: *c.State, self: *Db, sql: []const u8, params: ?bind.Table) !struct { i64, i64 } {
        if (comptime !has_sqlite) return unavailable();
        const h = try self.db();
        if (params == null and std.mem.indexOfScalar(u8, std.mem.trimEnd(u8, sql, " \t\r\n;"), ';') != null) {
            // several statements (schemas, migrations)
            const z = try engine.gpa.dupeSentinel(u8, sql, 0);
            defer engine.gpa.free(z);
            var msg: ?[*:0]u8 = null;
            if (sq.sqlite3_exec(h, z.ptr, null, null, &msg) != sq.OK) {
                defer sq.sqlite3_free(msg);
                return bind.fail("moon.db: {s}", .{if (msg) |m| std.mem.span(m) else "error"});
            }
            return .{ sq.sqlite3_changes64(h), sq.sqlite3_last_insert_rowid(h) };
        }
        const st = try prepare(l, h, sql, params);
        defer _ = sq.sqlite3_finalize(st);
        while (true) {
            const rc = sq.sqlite3_step(st);
            if (rc == sq.DONE) break;
            if (rc != sq.ROW) return bind.fail("moon.db: {s}", .{std.mem.span(sq.sqlite3_errmsg(h))});
        }
        return .{ sq.sqlite3_changes64(h), sq.sqlite3_last_insert_rowid(h) };
    }

    fn query(l: *c.State, self: *Db, sql: []const u8, params: ?bind.Table) !bind.Pushed {
        return rows(l, self, sql, params, std.math.maxInt(usize), .list);
    }

    fn one(l: *c.State, self: *Db, sql: []const u8, params: ?bind.Table) !bind.Pushed {
        return rows(l, self, sql, params, 1, .row);
    }

    fn value(l: *c.State, self: *Db, sql: []const u8, params: ?bind.Table) !bind.Pushed {
        return rows(l, self, sql, params, 1, .value);
    }

    fn transaction(l: *c.State, self: *Db, f: bind.Function) !bind.Pushed {
        if (comptime !has_sqlite) return unavailable();
        const h = try self.db();
        try execSimple(h, "BEGIN IMMEDIATE");
        c.lua_pushvalue(l, f.idx);
        if (c.lua_pcallk(l, 0, 1, 0, 0, null) != c.OK) {
            execSimple(h, "ROLLBACK") catch {};
            c.lua_error(l); // the error value is on top
        }
        execSimple(h, "COMMIT") catch |e| {
            execSimple(h, "ROLLBACK") catch {};
            return e;
        };
        return .{ .n = 1 };
    }

    fn closeDb(self: *Db) void {
        self.luaGc();
    }
};

fn unavailable() error{Lua} {
    return bind.fail("moon.db: SQLite is not part of the web build (run databases on the server)", .{});
}

fn available() bool {
    return has_sqlite;
}

fn execSimple(h: *sq.sqlite3, sql: [:0]const u8) !void {
    var msg: ?[*:0]u8 = null;
    if (sq.sqlite3_exec(h, sql.ptr, null, null, &msg) != sq.OK) {
        defer sq.sqlite3_free(msg);
        return bind.fail("moon.db: {s}", .{if (msg) |m| std.mem.span(m) else "error"});
    }
}

fn open(path: []const u8) !Db {
    if (comptime !has_sqlite) return unavailable();
    const a = engine.gpa;
    var full: []u8 = undefined;
    if (std.mem.eql(u8, path, ":memory:") or std.fs.path.isAbsolute(path)) {
        full = try a.dupe(u8, path);
    } else {
        if (std.mem.indexOf(u8, path, "..") != null) return bind.fail("moon.db.open: '{s}' leaves the save directory", .{path});
        const root = engine.vfs.save_root orelse ".";
        full = try std.fs.path.join(a, &.{ root, path });
        if (std.fs.path.dirname(full)) |dir| std.Io.Dir.cwd().createDirPath(engine.io, dir) catch {};
    }
    defer a.free(full);
    const z = try a.dupeSentinel(u8, full, 0);
    defer a.free(z);
    var h: ?*sq.sqlite3 = null;
    if (sq.sqlite3_open_v2(z.ptr, &h, sq.OPEN_READWRITE | sq.OPEN_CREATE | sq.OPEN_FULLMUTEX, null) != sq.OK) {
        defer _ = sq.sqlite3_close_v2(h);
        return bind.fail("moon.db.open {s}: {s}", .{ full, std.mem.span(sq.sqlite3_errmsg(h)) });
    }
    _ = sq.sqlite3_busy_timeout(h.?, 5000);
    execSimple(h.?, "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;") catch {};
    return .{ .handle = h };
}

fn prepare(l: *c.State, h: *sq.sqlite3, sql: []const u8, params: ?bind.Table) !*sq.stmt {
    var st: ?*sq.stmt = null;
    if (sq.sqlite3_prepare_v2(h, sql.ptr, @intCast(sql.len), &st, null) != sq.OK or st == null) {
        return bind.fail("moon.db: {s}", .{std.mem.span(sq.sqlite3_errmsg(h))});
    }
    errdefer _ = sq.sqlite3_finalize(st);
    if (params) |p| try bindParams(l, st.?, p.idx);
    return st.?;
}

fn bindParams(l: *c.State, st: *sq.stmt, t: c_int) !void {
    const n = sq.sqlite3_bind_parameter_count(st);
    var i: c_int = 1;
    while (i <= n) : (i += 1) {
        const name = sq.sqlite3_bind_parameter_name(st, i);
        if (name) |nm| {
            const s = std.mem.span(nm);
            if (s.len > 1 and s[0] != '?') {
                // :name / @name / $name -> params.name
                const key = try engine.gpa.dupeSentinel(u8, s[1..], 0);
                defer engine.gpa.free(key);
                _ = c.lua_getfield(l, t, key.ptr);
            } else _ = c.lua_rawgeti(l, t, i);
        } else _ = c.lua_rawgeti(l, t, i);
        defer c.lua_pop(l, 1);
        try bindValue(l, st, i, -1);
    }
}

fn bindValue(l: *c.State, st: *sq.stmt, i: c_int, idx: c_int) !void {
    const rc = switch (c.lua_type(l, idx)) {
        c.TNIL, c.TNONE => sq.sqlite3_bind_null(st, i),
        c.TBOOLEAN => sq.sqlite3_bind_int64(st, i, if (c.lua_toboolean(l, idx) != 0) 1 else 0),
        c.TNUMBER => if (c.lua_isinteger(l, idx) != 0)
            sq.sqlite3_bind_int64(st, i, c.lua_tointegerx(l, idx, null))
        else
            sq.sqlite3_bind_double(st, i, c.lua_tonumberx(l, idx, null)),
        c.TSTRING => blk: {
            const s = bind.toStr(l, idx).?;
            break :blk sq.sqlite3_bind_text(st, i, s.ptr, @intCast(s.len), sq.TRANSIENT);
        },
        else => return bind.fail("moon.db: parameter {d} is a {s} (use nil, boolean, number or string)", .{ i, bind.typeName(l, idx) }),
    };
    if (rc != sq.OK) return bind.fail("moon.db: cannot bind parameter {d}", .{i});
}

const Shape = enum { list, row, value };

fn rows(l: *c.State, self: *Db, sql: []const u8, params: ?bind.Table, limit: usize, shape: Shape) !bind.Pushed {
    if (comptime !has_sqlite) return unavailable();
    const h = try self.db();
    const st = try prepare(l, h, sql, params);
    defer _ = sq.sqlite3_finalize(st);
    if (shape == .list) c.lua_newtable(l);
    var count: usize = 0;
    while (count < limit) {
        const rc = sq.sqlite3_step(st);
        if (rc == sq.DONE) break;
        if (rc != sq.ROW) {
            if (shape == .list) c.lua_pop(l, 1);
            return bind.fail("moon.db: {s}", .{std.mem.span(sq.sqlite3_errmsg(h))});
        }
        count += 1;
        if (shape == .value) {
            pushColumn(l, st, 0);
            return .{ .n = 1 };
        }
        const cols = sq.sqlite3_column_count(st);
        c.lua_createtable(l, 0, cols);
        var k: c_int = 0;
        while (k < cols) : (k += 1) {
            if (sq.sqlite3_column_type(st, k) == sq.NULL) continue;
            pushColumn(l, st, k);
            c.lua_setfield(l, -2, sq.sqlite3_column_name(st, k));
        }
        if (shape == .row) return .{ .n = 1 };
        c.lua_rawseti(l, -2, @intCast(count));
    }
    if (shape != .list) c.lua_pushnil(l);
    return .{ .n = 1 };
}

fn pushColumn(l: *c.State, st: *sq.stmt, k: c_int) void {
    switch (sq.sqlite3_column_type(st, k)) {
        sq.INTEGER => c.lua_pushinteger(l, sq.sqlite3_column_int64(st, k)),
        sq.FLOAT => c.lua_pushnumber(l, sq.sqlite3_column_double(st, k)),
        sq.TEXT => {
            const n: usize = @intCast(sq.sqlite3_column_bytes(st, k));
            const p = sq.sqlite3_column_text(st, k);
            bind.pushStr(l, if (p) |q| q[0..n] else "");
        },
        sq.BLOB => {
            const n: usize = @intCast(sq.sqlite3_column_bytes(st, k));
            const p: ?[*]const u8 = @ptrCast(sq.sqlite3_column_blob(st, k));
            bind.pushStr(l, if (p) |q| q[0..n] else "");
        },
        else => c.lua_pushnil(l),
    }
}

test "sqlite round trip" {
    if (comptime !has_sqlite) return;
    var h: ?*sq.sqlite3 = null;
    try std.testing.expectEqual(@as(c_int, sq.OK), sq.sqlite3_open_v2(":memory:", &h, sq.OPEN_READWRITE | sq.OPEN_CREATE, null));
    defer _ = sq.sqlite3_close_v2(h);
    try std.testing.expectEqual(@as(c_int, sq.OK), sq.sqlite3_exec(h.?, "CREATE TABLE t (a INTEGER); INSERT INTO t VALUES (42);", null, null, null));
    var st: ?*sq.stmt = null;
    const sql = "SELECT a FROM t";
    try std.testing.expectEqual(@as(c_int, sq.OK), sq.sqlite3_prepare_v2(h.?, sql, sql.len, &st, null));
    defer _ = sq.sqlite3_finalize(st);
    try std.testing.expectEqual(@as(c_int, sq.ROW), sq.sqlite3_step(st.?));
    try std.testing.expectEqual(@as(i64, 42), sq.sqlite3_column_int64(st.?, 0));
}
