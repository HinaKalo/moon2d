//! Hand-written declarations for the part of the SQLite 3 C API moon.db uses (sqlite3.h of the
//! amalgamation fetched by build.zig.zon). Compiled into desktop and server builds, not the web.

pub const sqlite3 = opaque {};
pub const stmt = opaque {};

pub const OK = 0;
pub const ROW = 100;
pub const DONE = 101;

pub const INTEGER = 1;
pub const FLOAT = 2;
pub const TEXT = 3;
pub const BLOB = 4;
pub const NULL = 5;

pub const OPEN_READWRITE = 0x00000002;
pub const OPEN_CREATE = 0x00000004;
pub const OPEN_FULLMUTEX = 0x00010000;

/// A bind destructor. align(1): SQLITE_TRANSIENT is the address -1, which is not a valid aligned
/// function address on targets such as aarch64.
pub const Destructor = ?*align(1) const fn (?*anyopaque) callconv(.c) void;

/// SQLITE_TRANSIENT: SQLite copies the bound text/blob before the call returns.
pub const TRANSIENT: Destructor = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));

pub extern fn sqlite3_open_v2(filename: [*:0]const u8, db: *?*sqlite3, flags: c_int, vfs: ?[*:0]const u8) c_int;
pub extern fn sqlite3_close_v2(db: ?*sqlite3) c_int;
pub extern fn sqlite3_errmsg(db: ?*sqlite3) [*:0]const u8;
pub extern fn sqlite3_exec(db: *sqlite3, sql: [*:0]const u8, callback: ?*const anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
pub extern fn sqlite3_free(p: ?*anyopaque) void;
pub extern fn sqlite3_busy_timeout(db: *sqlite3, ms: c_int) c_int;
pub extern fn sqlite3_changes64(db: *sqlite3) i64;
pub extern fn sqlite3_last_insert_rowid(db: *sqlite3) i64;

pub extern fn sqlite3_prepare_v2(db: *sqlite3, sql: [*]const u8, n: c_int, out: *?*stmt, tail: ?*?[*]const u8) c_int;
pub extern fn sqlite3_finalize(s: ?*stmt) c_int;
pub extern fn sqlite3_step(s: *stmt) c_int;
pub extern fn sqlite3_reset(s: *stmt) c_int;

pub extern fn sqlite3_bind_parameter_count(s: *stmt) c_int;
pub extern fn sqlite3_bind_parameter_name(s: *stmt, i: c_int) ?[*:0]const u8;
pub extern fn sqlite3_bind_null(s: *stmt, i: c_int) c_int;
pub extern fn sqlite3_bind_int64(s: *stmt, i: c_int, v: i64) c_int;
pub extern fn sqlite3_bind_double(s: *stmt, i: c_int, v: f64) c_int;
pub extern fn sqlite3_bind_text(s: *stmt, i: c_int, v: [*]const u8, n: c_int, destructor: Destructor) c_int;
pub extern fn sqlite3_bind_blob(s: *stmt, i: c_int, v: ?*const anyopaque, n: c_int, destructor: Destructor) c_int;

pub extern fn sqlite3_column_count(s: *stmt) c_int;
pub extern fn sqlite3_column_name(s: *stmt, i: c_int) [*:0]const u8;
pub extern fn sqlite3_column_type(s: *stmt, i: c_int) c_int;
pub extern fn sqlite3_column_int64(s: *stmt, i: c_int) i64;
pub extern fn sqlite3_column_double(s: *stmt, i: c_int) f64;
pub extern fn sqlite3_column_text(s: *stmt, i: c_int) ?[*]const u8;
pub extern fn sqlite3_column_blob(s: *stmt, i: c_int) ?*const anyopaque;
pub extern fn sqlite3_column_bytes(s: *stmt, i: c_int) c_int;
