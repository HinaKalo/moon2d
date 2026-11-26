//! Small helpers shared across modules.
const std = @import("std");

/// Format into `buf` with a 0 terminator.
pub fn bufPrintZ(buf: []u8, comptime fmt: []const u8, args: anytype) ![:0]u8 {
    return std.fmt.bufPrintSentinel(buf, fmt, args, 0);
}

/// Duplicate a string with a 0 terminator.
pub fn dupeZ(alloc: std.mem.Allocator, s: []const u8) ![:0]u8 {
    return alloc.dupeSentinel(u8, s, 0);
}
