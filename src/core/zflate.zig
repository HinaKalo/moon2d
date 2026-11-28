//! Raw deflate (RFC 1951) on whole buffers: moon.pack.deflate/inflate and compressed network
//! messages. Network framing: 0xC1, u32 big-endian original length, raw deflate stream. 0xC1 is
//! the one byte MessagePack never uses, so a compressed message can not be mistaken for a value.
const std = @import("std");
const flate = std.compress.flate;

pub const Error = error{ OutOfMemory, Corrupt, TooLarge };

/// First byte of a compressed network message.
pub const frame_tag: u8 = 0xC1;
pub const frame_header_len = 5;

/// Network messages shorter than this are sent as they are.
pub const min_frame_input = 1024;

/// Compression level 1..9 (zlib's meaning: 1 fastest, 9 smallest).
pub fn levelOptions(level: u8) flate.Compress.Options {
    return switch (std.math.clamp(level, 1, 9)) {
        1 => .level_1,
        2 => .level_2,
        3 => .level_3,
        4 => .level_4,
        5 => .level_5,
        6 => .level_6,
        7 => .level_7,
        8 => .level_8,
        else => .level_9,
    };
}

/// Write `prefix` then the raw deflate stream of `data` into a new buffer (caller frees).
fn deflateInto(gpa: std.mem.Allocator, prefix: []const u8, data: []const u8, level: u8) Error![]u8 {
    var aw: std.Io.Writer.Allocating = std.Io.Writer.Allocating.initCapacity(gpa, @max(64, prefix.len + data.len / 2 + 64)) catch return error.OutOfMemory;
    errdefer aw.deinit();
    aw.writer.writeAll(prefix) catch return error.OutOfMemory;
    // the history window and the compressor state are big (~64 KB + ~224 KB): heap, not stack
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    const comp = try gpa.create(flate.Compress);
    defer gpa.destroy(comp);
    comp.* = flate.Compress.init(&aw.writer, window, .raw, levelOptions(level)) catch return error.OutOfMemory;
    comp.writer.writeAll(data) catch return error.OutOfMemory;
    comp.finish() catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

/// Raw deflate of `data` (caller frees).
pub fn deflate(gpa: std.mem.Allocator, data: []const u8, level: u8) Error![]u8 {
    return deflateInto(gpa, &.{}, data, level);
}

/// Inflate a raw deflate stream. Fails with TooLarge past `max` output bytes, Corrupt on bad
/// input (including bytes left over after the stream ends).
pub fn inflate(gpa: std.mem.Allocator, data: []const u8, max: usize) Error![]u8 {
    return inflateHint(gpa, data, max, null);
}

fn inflateHint(gpa: std.mem.Allocator, data: []const u8, max: usize, expect: ?usize) Error![]u8 {
    var in: std.Io.Reader = .fixed(data);
    // no buffer: the decompressor streams straight into the output, which is its history window
    var d: flate.Decompress = .init(&in, .raw, &.{});
    const first = expect orelse @min(max, data.len *| 4);
    var aw: std.Io.Writer.Allocating = std.Io.Writer.Allocating.initCapacity(gpa, @max(64, first)) catch return error.OutOfMemory;
    errdefer aw.deinit();
    while (true) {
        const have = aw.written().len;
        if (have > max) return error.TooLarge;
        _ = d.reader.stream(&aw.writer, .limited(max - have + 1)) catch |e| switch (e) {
            error.EndOfStream => break,
            error.ReadFailed => return error.Corrupt,
            error.WriteFailed => return error.OutOfMemory,
        };
    }
    if (aw.written().len > max) return error.TooLarge;
    // the deflate stream must be the whole input (it ends on a byte boundary after its last block)
    if (in.seek != in.end) return error.Corrupt;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

/// A compressed network message for `data`, or null when compressing does not make it smaller.
/// Caller frees.
pub fn frame(gpa: std.mem.Allocator, data: []const u8) Error!?[]u8 {
    if (data.len > std.math.maxInt(u32)) return null;
    var header: [frame_header_len]u8 = undefined;
    header[0] = frame_tag;
    std.mem.writeInt(u32, header[1..5], @intCast(data.len), .big);
    // level 3: snapshots are compressed per player on the writer threads; speed matters more
    const out = try deflateInto(gpa, &header, data, 3);
    if (out.len >= data.len) {
        gpa.free(out);
        return null;
    }
    return out;
}

/// Whether a received message is a compressed frame.
pub fn isFrame(bytes: []const u8) bool {
    return bytes.len >= frame_header_len and bytes[0] == frame_tag;
}

/// The original bytes of a compressed network message (caller frees).
pub fn unframe(gpa: std.mem.Allocator, bytes: []const u8, max: usize) Error![]u8 {
    if (!isFrame(bytes)) return error.Corrupt;
    const n = std.mem.readInt(u32, bytes[1..5], .big);
    if (n > max) return error.TooLarge;
    const out = try inflateHint(gpa, bytes[frame_header_len..], n, n);
    if (out.len != n) {
        gpa.free(out);
        return error.Corrupt;
    }
    return out;
}

test "deflate round trip" {
    const gpa = std.testing.allocator;
    var src: std.ArrayList(u8) = .empty;
    defer src.deinit(gpa);
    // repetitive with some noise, longer than the 32 KB history window
    var prng: std.Random.DefaultPrng = .init(7);
    for (0..100_000) |i| try src.append(gpa, if (i % 17 == 0) prng.random().int(u8) else @intCast('a' + i % 23));
    for ([_]u8{ 1, 6, 9 }) |level| {
        const z = try deflate(gpa, src.items, level);
        defer gpa.free(z);
        try std.testing.expect(z.len < src.items.len / 2);
        const back = try inflate(gpa, z, src.items.len);
        defer gpa.free(back);
        try std.testing.expectEqualSlices(u8, src.items, back);
        try std.testing.expectError(error.TooLarge, inflate(gpa, z, src.items.len - 1));
    }
    // empty input
    const z0 = try deflate(gpa, "", 6);
    defer gpa.free(z0);
    const b0 = try inflate(gpa, z0, 0);
    defer gpa.free(b0);
    try std.testing.expectEqual(@as(usize, 0), b0.len);
}

test "deflate rejects garbage" {
    const gpa = std.testing.allocator;
    try std.testing.expectError(error.Corrupt, inflate(gpa, &[_]u8{ 0xff, 0xff, 0xff, 0xff, 0x00, 0x13 }, 1000));
    const z = try deflate(gpa, "hello hello hello hello", 6);
    defer gpa.free(z);
    // truncated
    try std.testing.expectError(error.Corrupt, inflate(gpa, z[0 .. z.len - 1], 1000));
    // trailing bytes
    const extra = try std.mem.concat(gpa, u8, &.{ z, "xx" });
    defer gpa.free(extra);
    try std.testing.expectError(error.Corrupt, inflate(gpa, extra, 1000));
}

test "network frames" {
    const gpa = std.testing.allocator;
    const small = "short message";
    try std.testing.expect((try frame(gpa, small)) == null);
    const big = try gpa.alloc(u8, 4096);
    defer gpa.free(big);
    for (big, 0..) |*b, i| b.* = "abcdefgh"[i % 8];
    const f = (try frame(gpa, big)).?;
    defer gpa.free(f);
    try std.testing.expect(isFrame(f));
    try std.testing.expect(f.len < big.len / 4);
    const back = try unframe(gpa, f, 1 << 20);
    defer gpa.free(back);
    try std.testing.expectEqualSlices(u8, big, back);
    try std.testing.expectError(error.TooLarge, unframe(gpa, f, 100));
    // a lying length
    var bad = try gpa.dupe(u8, f);
    defer gpa.free(bad);
    std.mem.writeInt(u32, bad[1..5], @intCast(big.len + 1), .big);
    try std.testing.expectError(error.Corrupt, unframe(gpa, bad, 1 << 20));
}
