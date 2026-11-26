//! Logging: stderr + an in-memory ring buffer the debug console reads.
const std = @import("std");
const util = @import("util.zig");

pub const Level = enum { debug, info, warn, err };

const ring_size = 256;
const line_max = 240;

pub const Line = struct {
    level: Level = .info,
    len: usize = 0,
    buf: [line_max]u8 = undefined,

    pub fn text(self: *const Line) []const u8 {
        return self.buf[0..self.len];
    }
};

var lines: [ring_size]Line = @splat(.{});
var head: usize = 0;
var count: usize = 0;
pub var min_level: Level = .debug;
/// Logging happens from VM threads too (server rooms).
var ring_lock: util.SpinLock = .{};

pub fn write(level: Level, msg: []const u8) void {
    if (@backingInt(level) < @backingInt(min_level)) return;
    ring_lock.lock();
    defer ring_lock.unlock();
    var it = std.mem.splitScalar(u8, msg, '\n');
    while (it.next()) |part| {
        var line = &lines[head];
        line.level = level;
        line.len = @min(part.len, line_max);
        @memcpy(line.buf[0..line.len], part[0..line.len]);
        head = (head + 1) % ring_size;
        if (count < ring_size) count += 1;
    }
    const tag = switch (level) {
        .debug => "[debug] ",
        .info => "",
        .warn => "[warn] ",
        .err => "[error] ",
    };
    std.debug.print("{s}{s}\n", .{ tag, msg });
}

pub fn print(level: Level, comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch buf[0..];
    write(level, s);
}

pub fn info(comptime fmt: []const u8, args: anytype) void {
    print(.info, fmt, args);
}
pub fn warn(comptime fmt: []const u8, args: anytype) void {
    print(.warn, fmt, args);
}
pub fn err(comptime fmt: []const u8, args: anytype) void {
    print(.err, fmt, args);
}

/// Number of retained lines.
pub fn len() usize {
    return count;
}

/// i = 0 is the oldest retained line.
pub fn at(i: usize) *const Line {
    const start = (head + ring_size - count) % ring_size;
    return &lines[(start + i) % ring_size];
}

pub fn clear() void {
    count = 0;
}
