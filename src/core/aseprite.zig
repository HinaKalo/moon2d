//! Aseprite (.aseprite / .ase) decoder: frames composited from the visible layers (normal blending,
//! layer and cel opacity, linked cels, RGBA / grayscale / indexed), frame durations, tags and slices
//! (with 9-slice centers and pivots). Spec: https://github.com/aseprite/aseprite/blob/main/docs/ase-file-specs.md
const std = @import("std");

pub const Tag = struct { name: []const u8, from: u16, to: u16, direction: u8, repeat: u16 };
pub const SliceKey = struct { frame: u32, x: i32, y: i32, w: u32, h: u32, center: ?[4]i32 = null, pivot: ?[2]i32 = null };
pub const Slice = struct { name: []const u8, keys: []SliceKey };

pub const Sprite = struct {
    arena: std.heap.ArenaAllocator,
    w: u16,
    h: u16,
    /// RGBA pixels of each frame (w * h * 4)
    frames: [][]u8,
    durations: []u16,
    tags: []Tag,
    slices: []Slice,

    pub fn deinit(self: *Sprite) void {
        self.arena.deinit();
    }
};

pub const Error = error{ BadFile, Unsupported, OutOfMemory };

const Layer = struct { visible: bool, kind: u16, level: u16, opacity: u8, name: []const u8, hidden_by_parent: bool = false };
const Cel = struct { layer: u16, x: i16, y: i16, opacity: u8, w: u16 = 0, h: u16 = 0, pixels: []const u8 = &.{}, link: ?u16 = null };

const Cursor = struct {
    data: []const u8,
    pos: usize = 0,

    fn need(c: *Cursor, n: usize) Error![]const u8 {
        if (c.data.len - c.pos < n) return error.BadFile;
        const s = c.data[c.pos .. c.pos + n];
        c.pos += n;
        return s;
    }
    fn int(c: *Cursor, comptime T: type) Error!T {
        const s = try c.need(@sizeOf(T));
        return std.mem.readInt(T, s[0..@sizeOf(T)], .little);
    }
    fn skip(c: *Cursor, n: usize) Error!void {
        _ = try c.need(n);
    }
    fn string(c: *Cursor) Error![]const u8 {
        const n = try c.int(u16);
        return c.need(n);
    }
};

/// Convert a cel's pixels to RGBA.
fn toRgba(a: std.mem.Allocator, raw: []const u8, depth: u16, palette: []const [4]u8, transparent: u8) Error![]u8 {
    const bpp: usize = depth / 8;
    const n = raw.len / bpp;
    const out = try a.alloc(u8, n * 4);
    for (0..n) |i| {
        const o = out[i * 4 ..][0..4];
        switch (depth) {
            32 => @memcpy(o, raw[i * 4 ..][0..4]),
            16 => {
                o[0] = raw[i * 2];
                o[1] = raw[i * 2];
                o[2] = raw[i * 2];
                o[3] = raw[i * 2 + 1];
            },
            8 => {
                const idx = raw[i];
                if (idx == transparent or idx >= palette.len) {
                    @memset(o, 0);
                } else o.* = palette[idx];
            },
            else => return error.Unsupported,
        }
    }
    return out;
}

/// Source-over of a straight-alpha pixel with an extra opacity (0..255).
fn blend(dst: *[4]u8, src: [4]u8, opacity: u32) void {
    const sa = @as(u32, src[3]) * opacity / 255;
    if (sa == 0) return;
    const da = @as(u32, dst[3]);
    const out_a = sa + da * (255 - sa) / 255;
    if (out_a == 0) return;
    inline for (0..3) |k| {
        const sc = @as(u32, src[k]);
        const dc = @as(u32, dst[k]);
        dst[k] = @intCast((sc * sa + dc * da * (255 - sa) / 255) / out_a);
    }
    dst[3] = @intCast(out_a);
}

pub fn decode(gpa: std.mem.Allocator, data: []const u8) Error!Sprite {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    var c: Cursor = .{ .data = data };

    // header (128 bytes)
    _ = try c.int(u32);
    if (try c.int(u16) != 0xA5E0) return error.BadFile;
    const nframes = try c.int(u16);
    const w = try c.int(u16);
    const h = try c.int(u16);
    const depth = try c.int(u16);
    const flags = try c.int(u32);
    try c.skip(2 + 4 + 4);
    const transparent = (try c.need(1))[0];
    try c.skip(3 + 2 + 1 + 1 + 2 + 2 + 2 + 2 + 84);
    if (depth != 32 and depth != 16 and depth != 8) return error.Unsupported;
    if (w == 0 or h == 0) return error.BadFile;
    const layer_opacity_valid = flags & 1 != 0;

    var layers: std.ArrayList(Layer) = .empty;
    var palette: [256][4]u8 = @splat(.{ 0, 0, 0, 255 });
    var tags: std.ArrayList(Tag) = .empty;
    var slices: std.ArrayList(Slice) = .empty;
    const frames = try a.alloc([]u8, nframes);
    const durations = try a.alloc(u16, nframes);
    const frame_cels = try a.alloc([]Cel, nframes);

    for (0..nframes) |fi| {
        const frame_start = c.pos;
        const frame_bytes = try c.int(u32);
        if (try c.int(u16) != 0xF1FA) return error.BadFile;
        const old_chunks = try c.int(u16);
        durations[fi] = try c.int(u16);
        try c.skip(2);
        const new_chunks = try c.int(u32);
        const nchunks: u32 = if (new_chunks == 0) old_chunks else new_chunks;
        var cels: std.ArrayList(Cel) = .empty;

        for (0..nchunks) |_| {
            const chunk_start = c.pos;
            const size = try c.int(u32);
            const kind = try c.int(u16);
            if (size < 6 or chunk_start + size > data.len) return error.BadFile;
            var cc: Cursor = .{ .data = data[0 .. chunk_start + size], .pos = c.pos };
            switch (kind) {
                0x2004 => { // layer
                    const lflags = try cc.int(u16);
                    const ltype = try cc.int(u16);
                    const level = try cc.int(u16);
                    try cc.skip(2 + 2 + 2);
                    const opacity = (try cc.need(1))[0];
                    try cc.skip(3);
                    const name = try a.dupe(u8, try cc.string());
                    try layers.append(a, .{ .visible = lflags & 1 != 0, .kind = ltype, .level = level, .opacity = if (layer_opacity_valid) opacity else 255, .name = name });
                },
                0x2005 => { // cel
                    const li = try cc.int(u16);
                    const x = try cc.int(i16);
                    const y = try cc.int(i16);
                    const opacity = (try cc.need(1))[0];
                    const ctype = try cc.int(u16);
                    try cc.skip(2 + 5);
                    switch (ctype) {
                        0 => {
                            const cw = try cc.int(u16);
                            const ch = try cc.int(u16);
                            const raw = try cc.need(@as(usize, cw) * ch * (depth / 8));
                            try cels.append(a, .{ .layer = li, .x = x, .y = y, .opacity = opacity, .w = cw, .h = ch, .pixels = try toRgba(a, raw, depth, &palette, transparent) });
                        },
                        1 => try cels.append(a, .{ .layer = li, .x = x, .y = y, .opacity = opacity, .link = try cc.int(u16) }),
                        2 => {
                            const cw = try cc.int(u16);
                            const ch = try cc.int(u16);
                            const raw = try a.alloc(u8, @as(usize, cw) * ch * (depth / 8));
                            var in: std.Io.Reader = .fixed(cc.data[cc.pos..]);
                            var window: [std.compress.flate.max_window_len]u8 = undefined;
                            var z: std.compress.flate.Decompress = .init(&in, .zlib, &window);
                            z.reader.readSliceAll(raw) catch return error.BadFile;
                            try cels.append(a, .{ .layer = li, .x = x, .y = y, .opacity = opacity, .w = cw, .h = ch, .pixels = try toRgba(a, raw, depth, &palette, transparent) });
                        },
                        else => {}, // tilemap cels: not drawn
                    }
                },
                0x2019 => { // palette
                    const count = try cc.int(u32);
                    const first = try cc.int(u32);
                    const last = try cc.int(u32);
                    _ = count;
                    try cc.skip(8);
                    var i = first;
                    while (i <= last) : (i += 1) {
                        const pflags = try cc.int(u16);
                        const rgba = try cc.need(4);
                        if (i < 256) palette[i] = .{ rgba[0], rgba[1], rgba[2], rgba[3] };
                        if (pflags & 1 != 0) _ = try cc.string();
                    }
                },
                0x2018 => { // tags
                    const n = try cc.int(u16);
                    try cc.skip(8);
                    for (0..n) |_| {
                        const from = try cc.int(u16);
                        const to = try cc.int(u16);
                        const dir = (try cc.need(1))[0];
                        const rep = try cc.int(u16);
                        try cc.skip(6 + 3 + 1);
                        const name = try a.dupe(u8, try cc.string());
                        try tags.append(a, .{ .name = name, .from = from, .to = to, .direction = dir, .repeat = rep });
                    }
                },
                0x2022 => { // slice
                    const nkeys = try cc.int(u32);
                    const sflags = try cc.int(u32);
                    try cc.skip(4);
                    const name = try a.dupe(u8, try cc.string());
                    const keys = try a.alloc(SliceKey, nkeys);
                    for (keys) |*k| {
                        k.* = .{ .frame = try cc.int(u32), .x = try cc.int(i32), .y = try cc.int(i32), .w = try cc.int(u32), .h = try cc.int(u32) };
                        if (sflags & 1 != 0) k.center = .{ try cc.int(i32), try cc.int(i32), @intCast(try cc.int(u32)), @intCast(try cc.int(u32)) };
                        if (sflags & 2 != 0) k.pivot = .{ try cc.int(i32), try cc.int(i32) };
                    }
                    try slices.append(a, .{ .name = name, .keys = keys });
                },
                else => {},
            }
            c.pos = chunk_start + size;
        }
        c.pos = frame_start + frame_bytes;
        frame_cels[fi] = cels.items;
    }

    // a layer inside a hidden group is hidden
    {
        var hidden_at: ?u16 = null;
        for (layers.items) |*l| {
            if (hidden_at) |lvl| {
                if (l.level > lvl) {
                    l.hidden_by_parent = true;
                    continue;
                }
                hidden_at = null;
            }
            if (l.kind == 1 and !l.visible) hidden_at = l.level;
        }
    }

    // composite each frame: layers in order (bottom to top)
    const npix = @as(usize, w) * h;
    for (0..nframes) |fi| {
        const out = try a.alloc(u8, npix * 4);
        @memset(out, 0);
        for (layers.items, 0..) |l, li| {
            if (!l.visible or l.hidden_by_parent or l.kind != 0) continue;
            for (frame_cels[fi]) |cel0| {
                if (cel0.layer != li) continue;
                var cel = cel0;
                if (cel.link) |lf| {
                    if (lf >= nframes) continue;
                    for (frame_cels[lf]) |other| {
                        if (other.layer == li and other.link == null) {
                            cel.w, cel.h, cel.pixels = .{ other.w, other.h, other.pixels };
                            break;
                        }
                    }
                }
                const opacity = @as(u32, cel.opacity) * l.opacity / 255;
                var y: i32 = 0;
                while (y < cel.h) : (y += 1) {
                    const dy = cel.y + y;
                    if (dy < 0 or dy >= h) continue;
                    var x: i32 = 0;
                    while (x < cel.w) : (x += 1) {
                        const dx = cel.x + x;
                        if (dx < 0 or dx >= w) continue;
                        const si: usize = @intCast((y * cel.w + x) * 4);
                        const di: usize = @intCast((dy * @as(i32, w) + dx) * 4);
                        blend(out[di..][0..4], cel.pixels[si..][0..4].*, opacity);
                    }
                }
            }
        }
        frames[fi] = out;
    }

    return .{ .arena = arena, .w = w, .h = h, .frames = frames, .durations = durations, .tags = tags.items, .slices = slices.items };
}

// ---------------------------------------------------------------- tests

fn putInt(list: *std.ArrayList(u8), a: std.mem.Allocator, comptime T: type, v: T) !void {
    var b: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &b, v, .little);
    try list.appendSlice(a, &b);
}

test "decode a tiny RGBA sprite with two layers, a tag and a slice" {
    const a = std.testing.allocator;
    var f: std.ArrayList(u8) = .empty;
    defer f.deinit(a);
    // header
    try putInt(&f, a, u32, 0);
    try putInt(&f, a, u16, 0xA5E0);
    try putInt(&f, a, u16, 2); // frames
    try putInt(&f, a, u16, 2); // w
    try putInt(&f, a, u16, 1); // h
    try putInt(&f, a, u16, 32);
    try putInt(&f, a, u32, 1); // layer opacity valid
    try f.appendNTimes(a, 0, 128 - f.items.len);
    var chunks: std.ArrayList(u8) = .empty;
    defer chunks.deinit(a);
    for (0..2) |fi| {
        chunks.clearRetainingCapacity();
        var n: u32 = 0;
        if (fi == 0) {
            // two layers: bottom (visible), top (visible, opacity 128)
            for ([_]u8{ 255, 128 }, [_][]const u8{ "bg", "fg" }) |op, name| {
                var ch: std.ArrayList(u8) = .empty;
                defer ch.deinit(a);
                try putInt(&ch, a, u16, 1);
                try putInt(&ch, a, u16, 0);
                try putInt(&ch, a, u16, 0);
                try ch.appendNTimes(a, 0, 6);
                try ch.append(a, op);
                try ch.appendNTimes(a, 0, 3);
                try putInt(&ch, a, u16, @intCast(name.len));
                try ch.appendSlice(a, name);
                try putInt(&chunks, a, u32, @intCast(ch.items.len + 6));
                try putInt(&chunks, a, u16, 0x2004);
                try chunks.appendSlice(a, ch.items);
                n += 1;
            }
            // tag "walk" 0..1
            {
                var ch: std.ArrayList(u8) = .empty;
                defer ch.deinit(a);
                try putInt(&ch, a, u16, 1);
                try ch.appendNTimes(a, 0, 8);
                try putInt(&ch, a, u16, 0);
                try putInt(&ch, a, u16, 1);
                try ch.append(a, 0);
                try putInt(&ch, a, u16, 0);
                try ch.appendNTimes(a, 0, 10);
                try putInt(&ch, a, u16, 4);
                try ch.appendSlice(a, "walk");
                try putInt(&chunks, a, u32, @intCast(ch.items.len + 6));
                try putInt(&chunks, a, u16, 0x2018);
                try chunks.appendSlice(a, ch.items);
                n += 1;
            }
            // slice "pivot" with a pivot point
            {
                var ch: std.ArrayList(u8) = .empty;
                defer ch.deinit(a);
                try putInt(&ch, a, u32, 1);
                try putInt(&ch, a, u32, 2);
                try putInt(&ch, a, u32, 0);
                try putInt(&ch, a, u16, 5);
                try ch.appendSlice(a, "pivot");
                try putInt(&ch, a, u32, 0);
                try putInt(&ch, a, i32, 0);
                try putInt(&ch, a, i32, 0);
                try putInt(&ch, a, u32, 2);
                try putInt(&ch, a, u32, 1);
                try putInt(&ch, a, i32, 1);
                try putInt(&ch, a, i32, 1);
                try putInt(&chunks, a, u32, @intCast(ch.items.len + 6));
                try putInt(&chunks, a, u16, 0x2022);
                try chunks.appendSlice(a, ch.items);
                n += 1;
            }
            // raw cels: bg red at (0,0) 2x1, fg blue at (1,0) 1x1
            for ([_]u16{ 0, 1 }, [_]i16{ 0, 1 }, [_]u16{ 2, 1 }) |layer, x, cw| {
                var ch: std.ArrayList(u8) = .empty;
                defer ch.deinit(a);
                try putInt(&ch, a, u16, layer);
                try putInt(&ch, a, i16, x);
                try putInt(&ch, a, i16, 0);
                try ch.append(a, 255);
                try putInt(&ch, a, u16, 0);
                try ch.appendNTimes(a, 0, 7);
                try putInt(&ch, a, u16, cw);
                try putInt(&ch, a, u16, 1);
                for (0..cw) |_| try ch.appendSlice(a, if (layer == 0) &[_]u8{ 255, 0, 0, 255 } else &[_]u8{ 0, 0, 255, 255 });
                try putInt(&chunks, a, u32, @intCast(ch.items.len + 6));
                try putInt(&chunks, a, u16, 0x2005);
                try chunks.appendSlice(a, ch.items);
                n += 1;
            }
        } else {
            // frame 1: bg linked to frame 0
            var ch: std.ArrayList(u8) = .empty;
            defer ch.deinit(a);
            try putInt(&ch, a, u16, 0);
            try putInt(&ch, a, i16, 0);
            try putInt(&ch, a, i16, 0);
            try ch.append(a, 255);
            try putInt(&ch, a, u16, 1);
            try ch.appendNTimes(a, 0, 7);
            try putInt(&ch, a, u16, 0);
            try putInt(&chunks, a, u32, @intCast(ch.items.len + 6));
            try putInt(&chunks, a, u16, 0x2005);
            try chunks.appendSlice(a, ch.items);
            n += 1;
        }
        try putInt(&f, a, u32, @intCast(16 + chunks.items.len));
        try putInt(&f, a, u16, 0xF1FA);
        try putInt(&f, a, u16, @intCast(n));
        try putInt(&f, a, u16, if (fi == 0) 100 else 150);
        try f.appendNTimes(a, 0, 2);
        try putInt(&f, a, u32, n);
        try f.appendSlice(a, chunks.items);
    }

    var s = try decode(a, f.items);
    defer s.deinit();
    try std.testing.expectEqual(@as(u16, 2), s.w);
    try std.testing.expectEqual(@as(usize, 2), s.frames.len);
    try std.testing.expectEqual(@as(u16, 150), s.durations[1]);
    // frame 0: pixel 0 red, pixel 1 = blue at 50% over red
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, s.frames[0][0..4]);
    try std.testing.expect(s.frames[0][4] > 100 and s.frames[0][6] > 100 and s.frames[0][7] == 255);
    // frame 1: linked bg only
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 255, 0, 0, 255 }, s.frames[1]);
    try std.testing.expectEqualStrings("walk", s.tags[0].name);
    try std.testing.expectEqual(@as(u16, 1), s.tags[0].to);
    try std.testing.expectEqual(@as(i32, 1), s.slices[0].keys[0].pivot.?[0]);
}
