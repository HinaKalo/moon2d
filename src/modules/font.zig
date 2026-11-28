//! Fonts with on-demand glyphs at exact pixel sizes. A TTF font keeps its file bytes and one glyph
//! atlas per pixel size it is drawn at. A glyph is rasterized the first time it is drawn at a size and
//! shelf-packed into that size's texture, which grows when full. So:
//!   - text is always drawn 1:1 from an atlas baked at its size (no blurry up/down scaling),
//!   - CJK "just works" without baking tens of thousands of glyphs up front,
//!   - a new character costs one glyph upload, never an atlas rebuild (no hitch mid-game).
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

/// Output pixels per unit when measuring text. gfx sets this to the window scale while
/// window-resolution text (conf.hires_text) is active, so measured widths match what is drawn.
pub var measure_scale: f32 = 1;

const glyph_pad = 2;
const max_atlas_side = 4096;
/// Distinct pixel sizes per font; beyond this the nearest existing atlas is scaled.
const max_atlases = 32;
var blank_byte: u8 = 0;

/// Glyphs of one font at one pixel size, packed into a GRAY_ALPHA texture.
const Atlas = struct {
    px: i32,
    glyphs: std.ArrayList(rl.GlyphInfo) = .empty,
    recs: std.ArrayList(rl.Rectangle) = .empty,
    have: std.AutoHashMapUnmanaged(i32, void) = .empty,
    /// CPU copy of the texture (gray = 255, alpha = coverage), kept so the atlas can grow.
    pixels: []u8 = &.{},
    w: i32 = 0,
    h: i32 = 0,
    tex: ?rl.Texture2D = null,
    /// the texture must be re-created from `pixels` (it grew, or was never uploaded)
    dirty: bool = true,
    shelf_x: i32 = glyph_pad,
    shelf_y: i32 = glyph_pad,
    shelf_h: i32 = 0,
    full_warned: bool = false,

    fn init(px: i32) !Atlas {
        var a: Atlas = .{ .px = px };
        a.w = @intCast(std.math.ceilPowerOfTwoAssert(u32, @intCast(std.math.clamp(px * 16, 128, 1024))));
        a.h = @max(64, @divTrunc(a.w, 4));
        a.pixels = try engine.gpa.alloc(u8, @intCast(a.w * a.h * 2));
        fillBlank(a.pixels);
        return a;
    }

    fn deinit(self: *Atlas) void {
        if (self.tex) |t| if (engine.canDraw()) {
            rl.gl.rlDrawRenderBatchActive();
            rl.unloadTexture(t);
        };
        self.tex = null;
        self.glyphs.deinit(engine.gpa);
        self.recs.deinit(engine.gpa);
        self.have.deinit(engine.gpa);
        if (self.pixels.len > 0) engine.gpa.free(self.pixels);
        self.pixels = &.{};
    }

    fn fillBlank(px: []u8) void {
        var i: usize = 0;
        while (i + 1 < px.len) : (i += 2) {
            px[i] = 255;
            px[i + 1] = 0;
        }
    }

    /// A raylib Font viewing this atlas. Never pass it to rl.unloadFont (the arrays are ours).
    fn view(self: *Atlas) rl.Font {
        return .{
            .baseSize = self.px,
            .glyphCount = @intCast(self.glyphs.items.len),
            .glyphPadding = glyph_pad,
            .texture = self.tex.?,
            .recs = self.recs.items.ptr,
            .glyphs = self.glyphs.items.ptr,
        };
    }

    fn grow(self: *Atlas) bool {
        var nw = self.w;
        var nh = self.h;
        if (nh < nw and nh * 2 <= max_atlas_side) {
            nh *= 2;
        } else if (nw * 2 <= max_atlas_side) {
            nw *= 2;
        } else if (nh * 2 <= max_atlas_side) {
            nh *= 2;
        } else return false;
        const np = engine.gpa.alloc(u8, @intCast(nw * nh * 2)) catch return false;
        fillBlank(np);
        const old_row: usize = @intCast(self.w * 2);
        const new_row: usize = @intCast(nw * 2);
        var y: usize = 0;
        while (y < @as(usize, @intCast(self.h))) : (y += 1) {
            @memcpy(np[y * new_row ..][0..old_row], self.pixels[y * old_row ..][0..old_row]);
        }
        engine.gpa.free(self.pixels);
        self.pixels = np;
        self.w = nw;
        self.h = nh;
        self.dirty = true;
        return true;
    }

    /// Reserve a gw x gh cell (shelf packing); grows the atlas when needed.
    fn place(self: *Atlas, gw: i32, gh: i32) ?[2]i32 {
        while (true) {
            if (gw + 2 * glyph_pad <= self.w) {
                if (self.shelf_x + gw + glyph_pad > self.w) {
                    self.shelf_y += self.shelf_h + glyph_pad;
                    self.shelf_x = glyph_pad;
                    self.shelf_h = 0;
                }
                if (self.shelf_y + gh + glyph_pad <= self.h) {
                    const pos = [2]i32{ self.shelf_x, self.shelf_y };
                    self.shelf_x += gw + glyph_pad;
                    self.shelf_h = @max(self.shelf_h, gh);
                    return pos;
                }
            }
            if (!self.grow()) return null;
        }
    }

    fn upload(self: *Atlas, filter: engine.Filter) void {
        if (!engine.canDraw()) return;
        if (self.tex) |t| {
            // pending draws may still sample the old texture
            rl.gl.rlDrawRenderBatchActive();
            rl.unloadTexture(t);
        }
        self.tex = null;
        const img: rl.Image = .{ .data = self.pixels.ptr, .width = self.w, .height = self.h, .mipmaps = 1, .format = .uncompressed_gray_alpha };
        self.tex = rl.loadTextureFromImage(img) catch null;
        if (self.tex) |t| rl.setTextureFilter(t, if (filter == .nearest) .point else .bilinear);
        self.dirty = false;
    }

    /// Rasterize and pack the glyphs of `text` this atlas does not have yet.
    fn ensure(self: *Atlas, data: []const u8, filter: engine.Filter, text: []const u8) void {
        var missing: [128]i32 = undefined;
        var n: usize = 0;
        var view_it = std.unicode.Utf8View.init(text) catch return;
        var it = view_it.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp < 32) continue;
            const gop = self.have.getOrPut(engine.gpa, @intCast(cp)) catch return;
            if (gop.found_existing) continue;
            missing[n] = @intCast(cp);
            n += 1;
            if (n == missing.len) {
                self.add(data, missing[0..n]);
                n = 0;
            }
        }
        if (n > 0) self.add(data, missing[0..n]);
        if (self.dirty) self.upload(filter);
    }

    fn add(self: *Atlas, data: []const u8, cps: []const i32) void {
        rl.setTraceLogLevel(.err);
        defer rl.setTraceLogLevel(.warning);
        const glyphs = rl.loadFontData(data, self.px, cps, .default) catch {
            log.warn("font: cannot rasterize {d} glyphs at {d}px", .{ cps.len, self.px });
            return;
        };
        defer rl.unloadFontData(glyphs);
        for (glyphs) |g| {
            const iw: i32 = g.image.width;
            const ih: i32 = g.image.height;
            var rec: rl.Rectangle = .{ .x = 0, .y = 0, .width = @floatFromInt(iw), .height = @floatFromInt(ih) };
            if (iw > 0 and ih > 0 and g.value != ' ') {
                if (self.place(iw, ih)) |pos| {
                    rec.x = @floatFromInt(pos[0]);
                    rec.y = @floatFromInt(pos[1]);
                    self.blit(g.image, pos[0], pos[1]);
                } else {
                    rec.width = 0;
                    rec.height = 0;
                    if (!self.full_warned) log.warn("font: {d}px atlas is full; further glyphs are skipped", .{self.px});
                    self.full_warned = true;
                }
            }
            var gi = g;
            gi.image = .{ .data = @ptrCast(&blank_byte), .width = 0, .height = 0, .mipmaps = 1, .format = .uncompressed_grayscale };
            self.glyphs.append(engine.gpa, gi) catch return;
            self.recs.append(engine.gpa, rec) catch {
                _ = self.glyphs.pop();
                return;
            };
        }
    }

    /// Copy a GRAYSCALE glyph image into the atlas (and the live texture unless it is re-created anyway).
    fn blit(self: *Atlas, img: rl.Image, x: i32, y: i32) void {
        const iw: usize = @intCast(img.width);
        const ih: usize = @intCast(img.height);
        const src: [*]const u8 = @ptrCast(img.data);
        const row: usize = @intCast(self.w * 2);
        const tmp = engine.gpa.alloc(u8, iw * ih * 2) catch return;
        defer engine.gpa.free(tmp);
        for (0..ih) |j| {
            for (0..iw) |i| {
                const v = src[j * iw + i];
                const o = (@as(usize, @intCast(y)) + j) * row + (@as(usize, @intCast(x)) + i) * 2;
                self.pixels[o] = 255;
                self.pixels[o + 1] = v;
                tmp[(j * iw + i) * 2] = 255;
                tmp[(j * iw + i) * 2 + 1] = v;
            }
        }
        if (!self.dirty and engine.canDraw()) {
            if (self.tex) |t| rl.updateTextureRec(t, .{ .x = @floatFromInt(x), .y = @floatFromInt(y), .width = @floatFromInt(iw), .height = @floatFromInt(ih) }, tmp.ptr);
        }
    }
};

pub const FontObj = struct {
    data: ?[]u8 = null, // null => raylib default font
    base_size: i32 = 10,
    atlases: std.AutoArrayHashMapUnmanaged(i32, *Atlas) = .empty,
    filter: engine.Filter = .nearest,
    path: ?[]const u8 = null,
    refs: u32 = 1,
    line_height: f32 = 1.2,
    spacing: f32 = 0,

    fn atlasFor(self: *FontObj, size: f32) ?*Atlas {
        if (self.data == null or !engine.canDraw()) return null;
        const px: i32 = @intFromFloat(std.math.clamp(@round(size), 1, 512));
        if (self.atlases.get(px)) |a| return a;
        if (self.atlases.count() >= max_atlases) {
            var best: ?*Atlas = null;
            var best_d: i32 = std.math.maxInt(i32);
            for (self.atlases.values()) |a| {
                // prefer a larger atlas (scaling down stays sharper than scaling up)
                const d = if (a.px >= px) a.px - px else (px - a.px) * 2;
                if (d < best_d) {
                    best_d = d;
                    best = a;
                }
            }
            return best;
        }
        const a = engine.gpa.create(Atlas) catch return null;
        a.* = Atlas.init(px) catch {
            engine.gpa.destroy(a);
            return null;
        };
        self.atlases.put(engine.gpa, px, a) catch {
            a.deinit();
            engine.gpa.destroy(a);
            return null;
        };
        return a;
    }

    /// The raylib font for drawing `text` at `size`, with every glyph of `text` present.
    /// The result is only valid until the next call (glyph arrays may grow).
    pub fn fontFor(self: *FontObj, text: []const u8, size: f32) rl.Font {
        const a = self.atlasFor(size) orelse return rl.getFontDefault() catch unreachable;
        a.ensure(self.data.?, self.filter, text);
        if (a.tex == null or a.glyphs.items.len == 0) return rl.getFontDefault() catch unreachable;
        return a.view();
    }

    /// Bake the glyphs of `text` at the base size and every size already in use.
    pub fn preload(self: *FontObj, text: []const u8) void {
        if (self.data == null or !engine.canDraw()) return;
        _ = self.atlasFor(@floatFromInt(self.base_size));
        for (self.atlases.values()) |a| a.ensure(self.data.?, self.filter, text);
    }

    pub fn setFilter(self: *FontObj, f: engine.Filter) void {
        self.filter = f;
        if (!engine.canDraw()) return;
        for (self.atlases.values()) |a| if (a.tex) |t| rl.setTextureFilter(t, if (f == .nearest) .point else .bilinear);
    }

    /// Drop all atlases (the font file changed, or the font is going away).
    fn reset(self: *FontObj) void {
        for (self.atlases.values()) |a| {
            a.deinit();
            engine.gpa.destroy(a);
        }
        self.atlases.clearRetainingCapacity();
    }

    pub fn deinit(self: *FontObj) void {
        self.reset();
        self.atlases.deinit(engine.gpa);
        if (self.data) |d| engine.gpa.free(d);
        self.data = null;
    }
};

var default_font: FontObj = .{};
var default_ready = false;
var cjk_fallback: ?*FontObj = null;
var cjk_tried = false;

pub fn defaultFont() *FontObj {
    if (!default_ready) {
        default_ready = true;
        default_font = .{ .base_size = engine.conf.font_size };
        if (engine.conf.font) |path| {
            if (loadFromVfs(path, engine.conf.font_size)) |f| {
                default_font = f;
            } else |_| log.warn("font: cannot load conf.font '{s}', using built-in font", .{path});
        }
    }
    return &default_font;
}

/// System fonts with Chinese/Japanese/Korean glyphs, tried in order (Windows, Linux distributions,
/// macOS). Font collections (.ttc) work: their first font is used.
const cjk_candidates = [_][]const u8{
    "C:/Windows/Fonts/simhei.ttf",
    "C:/Windows/Fonts/Deng.ttf",
    "C:/Windows/Fonts/msyh.ttc",
    "C:/Windows/Fonts/simkai.ttf",
    // Debian / Ubuntu (fonts-noto-cjk, fonts-wqy-microhei, fonts-wqy-zenhei, fonts-droid-fallback)
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    "/usr/share/fonts/truetype/droid/DroidSansFallbackFull.ttf",
    // Arch, Fedora
    "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/wenquanyi/wqy-microhei/wqy-microhei.ttc",
    "/usr/share/fonts/wqy-microhei/wqy-microhei.ttc",
    // macOS
    "/System/Library/Fonts/STHeiti Medium.ttc",
    "/System/Library/Fonts/Hiragino Sans GB.ttc",
    "/Library/Fonts/Arial Unicode.ttf",
    "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
};

/// Desktop-only fallback for non-ASCII text when the game did not ship a font. MOON_CJK_FONT (a
/// .ttf/.otf/.ttc path) is tried before the built-in list.
pub fn cjkFallback() ?*FontObj {
    if (cjk_tried) return cjk_fallback;
    cjk_tried = true;
    if (engine.is_web) return null;
    if (engine.getEnv("MOON_CJK_FONT")) |p| {
        if (useFallback(p)) |obj| return obj;
        log.warn("font: MOON_CJK_FONT '{s}' could not be loaded", .{p});
    }
    for (cjk_candidates) |p| {
        if (useFallback(p)) |obj| return obj;
    }
    log.warn("font: no system font with CJK glyphs found (set MOON_CJK_FONT or conf.font)", .{});
    return null;
}

fn useFallback(p: []const u8) ?*FontObj {
    const raw = std.Io.Dir.cwd().readFileAlloc(engine.io, p, engine.gpa, .unlimited) catch return null;
    const data = standaloneFont(engine.gpa, raw) catch |e| {
        engine.gpa.free(raw);
        log.warn("font: {s}: {s}", .{ p, @errorName(e) });
        return null;
    };
    const obj = engine.gpa.create(FontObj) catch {
        engine.gpa.free(data);
        return null;
    };
    obj.* = .{ .data = data, .base_size = @max(engine.conf.font_size, 12), .filter = .linear };
    cjk_fallback = obj;
    log.info("font: using system fallback {s} for non-ASCII text", .{p});
    return obj;
}

pub fn loadFromVfs(path: []const u8, size: i32) !FontObj {
    const data = try standaloneFont(engine.gpa, try engine.vfs.read(path));
    var obj: FontObj = .{ .data = data, .base_size = size, .path = engine.dupe(path) };
    obj.filter = engine.conf.filter;
    return obj;
}

fn be16(b: []const u8, at: usize) error{BadFont}!u16 {
    if (at + 2 > b.len) return error.BadFont;
    return std.mem.readInt(u16, b[at..][0..2], .big);
}

fn be32(b: []const u8, at: usize) error{BadFont}!u32 {
    if (at + 4 > b.len) return error.BadFont;
    return std.mem.readInt(u32, b[at..][0..4], .big);
}

/// Font bytes raylib can read. raylib rasterizes from offset 0, but a font collection (.ttc: one
/// file, several fonts sharing tables) starts with a 'ttcf' header instead of a font. For one, the
/// first font is copied out as a standalone TrueType/OpenType file (its table directory and the
/// tables it uses, offsets rewritten). Takes ownership of `data`; other fonts are returned as they are.
pub fn standaloneFont(gpa: std.mem.Allocator, data: []u8) ![]u8 {
    if (data.len < 12 or !std.mem.eql(u8, data[0..4], "ttcf")) return data;
    defer gpa.free(data);
    if (try be32(data, 8) == 0) return error.BadFont; // no fonts in the collection
    const start = try be32(data, 12);
    const n = try be16(data, start + 4);
    if (n == 0 or n > 512) return error.BadFont;
    const dir_len = 12 + 16 * @as(usize, n);
    // size of the new file: the directory, then every table padded to 4 bytes
    var total: usize = dir_len;
    for (0..n) |i| {
        const rec = start + 12 + 16 * i;
        const off = try be32(data, rec + 8);
        const len = try be32(data, rec + 12);
        if (@as(usize, off) + len > data.len) return error.BadFont;
        total += (@as(usize, len) + 3) & ~@as(usize, 3);
    }
    const out = try gpa.alloc(u8, total);
    errdefer gpa.free(out);
    @memset(out, 0);
    // offset table: sfnt version, numTables, searchRange, entrySelector, rangeShift (as they were)
    @memcpy(out[0..12], data[start..][0..12]);
    var at: usize = dir_len;
    for (0..n) |i| {
        const rec = start + 12 + 16 * i;
        const off = try be32(data, rec + 8);
        const len = try be32(data, rec + 12);
        const dst = 12 + 16 * i;
        @memcpy(out[dst..][0..8], data[rec..][0..8]); // tag, checksum
        std.mem.writeInt(u32, out[dst + 8 ..][0..4], @intCast(at), .big);
        std.mem.writeInt(u32, out[dst + 12 ..][0..4], len, .big);
        @memcpy(out[at..][0..len], data[off..][0..len]);
        at += (@as(usize, len) + 3) & ~@as(usize, 3);
    }
    return out;
}

test "standaloneFont copies the first font out of a collection" {
    const gpa = std.testing.allocator;
    // a collection with one font of two tables ('cmap' 3 bytes, 'head' 4 bytes)
    var ttc: std.ArrayList(u8) = .empty;
    defer ttc.deinit(gpa);
    const w = struct {
        fn u32be(list: *std.ArrayList(u8), a: std.mem.Allocator, v: u32) !void {
            var b: [4]u8 = undefined;
            std.mem.writeInt(u32, &b, v, .big);
            try list.appendSlice(a, &b);
        }
        fn u16be(list: *std.ArrayList(u8), a: std.mem.Allocator, v: u16) !void {
            var b: [2]u8 = undefined;
            std.mem.writeInt(u16, &b, v, .big);
            try list.appendSlice(a, &b);
        }
    };
    try ttc.appendSlice(gpa, "ttcf");
    try w.u32be(&ttc, gpa, 0x00010000);
    try w.u32be(&ttc, gpa, 1); // one font
    try w.u32be(&ttc, gpa, 16); // at 16
    try w.u32be(&ttc, gpa, 0x00010000); // sfnt version
    try w.u16be(&ttc, gpa, 2);
    try w.u16be(&ttc, gpa, 32);
    try w.u16be(&ttc, gpa, 1);
    try w.u16be(&ttc, gpa, 0);
    // tables follow the directory: 16 + 12 + 32 = 60
    try ttc.appendSlice(gpa, "cmap");
    try w.u32be(&ttc, gpa, 0xAAAAAAAA);
    try w.u32be(&ttc, gpa, 60);
    try w.u32be(&ttc, gpa, 3);
    try ttc.appendSlice(gpa, "head");
    try w.u32be(&ttc, gpa, 0xBBBBBBBB);
    try w.u32be(&ttc, gpa, 64);
    try w.u32be(&ttc, gpa, 4);
    try ttc.appendSlice(gpa, "abc\x00wxyz");
    const out = try standaloneFont(gpa, try gpa.dupe(u8, ttc.items));
    defer gpa.free(out);
    try std.testing.expectEqual(@as(usize, 12 + 32 + 4 + 4), out.len);
    try std.testing.expectEqual(@as(u32, 0x00010000), std.mem.readInt(u32, out[0..4], .big));
    try std.testing.expectEqualStrings("cmap", out[12..16]);
    const cmap_off = std.mem.readInt(u32, out[20..24], .big);
    try std.testing.expectEqualStrings("abc", out[cmap_off..][0..3]);
    try std.testing.expectEqualStrings("head", out[28..32]);
    const head_off = std.mem.readInt(u32, out[36..40], .big);
    try std.testing.expectEqualStrings("wxyz", out[head_off..][0..4]);
    // a plain font comes back untouched; a truncated collection is an error
    const plain = try gpa.dupe(u8, "\x00\x01\x00\x00rest-of-a-font");
    const same = try standaloneFont(gpa, plain);
    defer gpa.free(same);
    try std.testing.expectEqual(plain.ptr, same.ptr);
    try std.testing.expectError(error.BadFont, standaloneFont(gpa, try gpa.dupe(u8, ttc.items[0..40])));
}

fn hasNonAscii(text: []const u8) bool {
    for (text) |b| if (b >= 0x80) return true;
    return false;
}

/// Pick the font to use for `text`: the requested one, or the CJK fallback when the requested font is
/// the built-in bitmap font and the text has non-ASCII characters.
pub fn resolve(f: *FontObj, text: []const u8) *FontObj {
    // headless measuring uses approximate metrics and never needs real glyphs
    if (f.data == null and engine.canDraw() and hasNonAscii(text)) {
        if (cjkFallback()) |fb| return fb;
    }
    return f;
}

// ---------------------------------------------------------------- measuring & layout
/// Size of `text` in units of the current drawing space (see `measure_scale`).
pub fn measure(f: *FontObj, text: [:0]const u8, size: f32) rl.Vector2 {
    return measureAt(f, text, size, measure_scale);
}

/// Size of `text` measured with glyphs baked at `size * k` output pixels, returned in units of `size`.
pub fn measureAt(f: *FontObj, text: [:0]const u8, size: f32, k: f32) rl.Vector2 {
    const ff = resolve(f, text);
    if (!engine.canDraw()) {
        // Headless approximation: monospace at 0.6em.
        var lines: f32 = 1;
        var widest: usize = 0;
        var cur: usize = 0;
        var view = std.unicode.Utf8View.init(text) catch return .{ .x = 0, .y = size };
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp == '\n') {
                lines += 1;
                widest = @max(widest, cur);
                cur = 0;
            } else cur += if (cp >= 0x2E80) 2 else 1;
        }
        widest = @max(widest, cur);
        return .{ .x = @as(f32, @floatFromInt(widest)) * size * 0.5, .y = lines * size * ff.line_height };
    }
    const out = size * k;
    const v = rl.measureTextEx(ff.fontFor(text, out), text, out, spacingFor(ff, out));
    return .{ .x = v.x / k, .y = v.y / k };
}

pub fn spacingFor(f: *FontObj, size: f32) f32 {
    if (f.data == null) return @max(1, size / 10);
    return f.spacing;
}

fn isCjk(cp: u21) bool {
    return (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF) or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF) or (cp >= 0x3000 and cp <= 0x303F);
}

/// Greedy word wrap. Latin words break at spaces; CJK characters may break anywhere.
/// Returns line slices into `text`.
pub fn wrap(alloc: std.mem.Allocator, f: *FontObj, text: []const u8, size: f32, max_w: f32) ![][]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    errdefer lines.deinit(alloc);
    var para_it = std.mem.splitScalar(u8, text, '\n');
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    while (para_it.next()) |para| {
        if (max_w <= 0) {
            try lines.append(alloc, para);
            continue;
        }
        var line_start: usize = 0;
        var last_break: ?usize = null; // byte index where a break is allowed (exclusive end)
        var i: usize = 0;
        while (i < para.len) {
            const cp_len = std.unicode.utf8ByteSequenceLength(para[i]) catch 1;
            const end = @min(i + cp_len, para.len);
            const cp = std.unicode.utf8Decode(para[i..end]) catch para[i];
            // width of [line_start, end)
            buf.clearRetainingCapacity();
            try buf.appendSlice(alloc, para[line_start..end]);
            try buf.append(alloc, 0);
            const w = measure(f, buf.items[0 .. buf.items.len - 1 :0], size).x;
            if (w > max_w and end - line_start > cp_len) {
                const brk = last_break orelse i;
                try lines.append(alloc, std.mem.trimEnd(u8, para[line_start..brk], " "));
                line_start = brk;
                while (line_start < para.len and para[line_start] == ' ') line_start += 1;
                last_break = null;
                i = line_start;
                continue;
            }
            if (cp == ' ') last_break = end else if (isCjk(cp)) last_break = end;
            if (isCjk(cp) and i > line_start) {
                // also allow a break before a CJK character
                if (last_break == null or last_break.? < i) last_break = i;
            }
            i = end;
        }
        try lines.append(alloc, para[line_start..]);
    }
    return lines.toOwnedSlice(alloc);
}

// ---------------------------------------------------------------- Lua userdata
pub const Font = struct {
    pub const lua_meta = "moon.Font";
    obj: *FontObj,

    pub const lua_methods = .{
        .height = height,
        .width = width,
        .size = size,
        .preload = preload,
        .set_line_height = setLineHeight,
        .set_spacing = setSpacing,
        .set_filter = setFilter,
    };
    pub const lua_docs = .{
        .height = .{ "", "number", "Line height in pixels at the font's base size." },
        .width = .{ "text: string, size?: number", "number", "Width of `text` in pixels." },
        .size = .{ "", "integer", "Base size the font was loaded at." },
        .preload = .{ "text: string", "", "Bake all glyphs of `text` now at the sizes in use (avoids the tiny cost on first draw)." },
        .set_line_height = .{ "factor: number", "", "Line height as a multiple of the font size (default 1.2)." },
        .set_spacing = .{ "px: number", "", "Extra spacing between glyphs." },
        .set_filter = .{ "filter: 'nearest'|'linear'", "", "Texture filter of the glyph atlases." },
    };

    fn height(self: *Font) f32 {
        return @as(f32, @floatFromInt(self.obj.base_size)) * self.obj.line_height;
    }
    fn width(self: *Font, text: [:0]const u8, sz: ?f32) f32 {
        return measure(self.obj, text, sz orelse @floatFromInt(self.obj.base_size)).x;
    }
    fn size(self: *Font) i32 {
        return self.obj.base_size;
    }
    fn preload(self: *Font, text: []const u8) void {
        self.obj.preload(text);
    }
    fn setLineHeight(self: *Font, f: f32) void {
        self.obj.line_height = f;
    }
    fn setSpacing(self: *Font, px: f32) void {
        self.obj.spacing = px;
    }
    fn setFilter(self: *Font, f: engine.Filter) void {
        self.obj.setFilter(f);
    }

    pub fn luaGc(self: *Font) void {
        if (self.obj == &default_font) return;
        if (self.obj.refs > 1) {
            self.obj.refs -= 1;
            return;
        }
        if (self.obj.path) |p| _ = cache.remove(p);
        self.obj.deinit();
        engine.gpa.destroy(self.obj);
    }
};

/// path@size -> font (shared between Lua handles via refcount)
var cache: std.StringHashMapUnmanaged(*FontObj) = .empty;

pub fn newFont(path: []const u8, sz: i32) !*FontObj {
    var key_buf: [600]u8 = undefined;
    const key = try std.fmt.bufPrint(&key_buf, "{s}@{d}", .{ path, sz });
    if (cache.get(key)) |f| {
        f.refs += 1;
        return f;
    }
    const obj = try engine.gpa.create(FontObj);
    errdefer engine.gpa.destroy(obj);
    obj.* = try loadFromVfs(path, sz);
    obj.path = engine.dupe(key);
    try cache.put(engine.gpa, obj.path.?, obj);
    return obj;
}

/// Hot reload: rebuild fonts whose file changed.
pub fn onFileChanged(path: []const u8) void {
    var it = cache.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        const at = std.mem.lastIndexOfScalar(u8, key, '@') orelse continue;
        if (!std.mem.eql(u8, key[0..at], path)) continue;
        const obj = e.value_ptr.*;
        const data = engine.vfs.read(path) catch continue;
        if (obj.data) |d| engine.gpa.free(d);
        obj.data = data;
        obj.reset();
        log.info("reloaded font {s}", .{path});
    }
}

pub fn shutdown() void {
    if (default_ready) default_font.deinit();
    default_ready = false;
    if (cjk_fallback) |f| {
        f.deinit();
        engine.gpa.destroy(f);
    }
    cjk_fallback = null;
    cjk_tried = false;
    cache.clearAndFree(engine.gpa);
}

test "wrap splits latin and cjk" {
    const gpa = std.testing.allocator;
    var f: FontObj = .{};
    const lines = try wrap(gpa, &f, "hello world foo", 10, 60);
    defer gpa.free(lines);
    // headless metrics: 0.5em per latin char -> 5px at size 10, so 60px fits "hello world"
    try std.testing.expectEqual(@as(usize, 2), lines.len);
    try std.testing.expectEqualStrings("hello world", lines[0]);
    try std.testing.expectEqualStrings("foo", lines[1]);
    const cjk = try wrap(gpa, &f, "你好世界你好", 10, 40);
    defer gpa.free(cjk);
    // CJK chars count 2 columns -> 10px each, 4 per 40px line
    try std.testing.expectEqual(@as(usize, 2), cjk.len);
    try std.testing.expectEqualStrings("你好世界", cjk[0]);
}

test "atlas shelf packing grows and keeps glyphs in bounds" {
    engine.gpa = std.testing.allocator;
    var a = try Atlas.init(10);
    defer {
        a.tex = null; // never uploaded in tests
        a.glyphs.deinit(engine.gpa);
        a.recs.deinit(engine.gpa);
        a.have.deinit(engine.gpa);
        engine.gpa.free(a.pixels);
    }
    const w0 = a.w;
    const h0 = a.h;
    var placed: usize = 0;
    while (placed < 400) : (placed += 1) {
        const pos = a.place(14, 17) orelse return error.TestUnexpectedResult;
        try std.testing.expect(pos[0] >= glyph_pad and pos[1] >= glyph_pad);
        try std.testing.expect(pos[0] + 14 + glyph_pad <= a.w and pos[1] + 17 + glyph_pad <= a.h);
    }
    try std.testing.expect(a.w * a.h > w0 * h0);
    try std.testing.expectEqual(@as(usize, @intCast(a.w * a.h * 2)), a.pixels.len);
}
