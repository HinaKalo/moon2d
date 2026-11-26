//! Fonts with on-demand glyphs. raylib bakes a fixed codepoint set into an atlas, so each Font keeps
//! the TTF bytes and the set of codepoints seen so far; when text with new codepoints is drawn the
//! atlas is rebuilt once with the enlarged set. This makes CJK text "just work" without baking
//! tens of thousands of glyphs up front.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const FontObj = struct {
    data: ?[]u8 = null, // null => raylib default font
    base_size: i32 = 10,
    font: rl.Font = undefined,
    loaded: bool = false,
    codepoints: std.AutoArrayHashMapUnmanaged(i32, void) = .empty,
    filter: engine.Filter = .nearest,
    path: ?[]const u8 = null,
    refs: u32 = 1,
    line_height: f32 = 1.2,
    spacing: f32 = 0,

    fn rebuild(self: *FontObj) void {
        const data = self.data orelse return;
        if (!engine.canDraw()) return;
        if (self.loaded) rl.unloadFont(self.font);
        const cps = self.codepoints.keys();
        // raylib warns for every glyph taller than the nominal size (common in CJK fonts); keep the
        // log readable while baking. Shader errors elsewhere are still reported at warning level.
        rl.setTraceLogLevel(.err);
        defer rl.setTraceLogLevel(.warning);
        self.font = rl.loadFontFromMemory(".ttf", data, self.base_size, cps) catch {
            log.warn("font: failed to build atlas ({d} glyphs)", .{cps.len});
            self.font = rl.getFontDefault() catch unreachable;
            self.loaded = false;
            return;
        };
        self.loaded = true;
        const f: rl.TextureFilter = if (self.filter == .nearest) .point else .bilinear;
        rl.setTextureFilter(self.font.texture, f);
    }

    /// Make sure every codepoint in `text` is in the atlas.
    pub fn ensure(self: *FontObj, text: []const u8) void {
        if (self.data == null) return;
        var added = false;
        var view = std.unicode.Utf8View.init(text) catch return;
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp < 32) continue;
            const gop = self.codepoints.getOrPut(engine.gpa, @intCast(cp)) catch return;
            if (!gop.found_existing) added = true;
        }
        if (added or !self.loaded) self.rebuild();
    }

    pub fn raylibFont(self: *FontObj) rl.Font {
        if (self.data == null or !self.loaded) return rl.getFontDefault() catch unreachable;
        return self.font;
    }

    pub fn deinit(self: *FontObj) void {
        if (self.loaded and engine.canDraw()) rl.unloadFont(self.font);
        self.loaded = false;
        self.codepoints.deinit(engine.gpa);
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

/// Desktop-only fallback for non-ASCII text when the game did not ship a font.
pub fn cjkFallback() ?*FontObj {
    if (cjk_tried) return cjk_fallback;
    cjk_tried = true;
    if (engine.is_web) return null;
    const candidates = [_][]const u8{
        "C:/Windows/Fonts/simhei.ttf",
        "C:/Windows/Fonts/Deng.ttf",
        "C:/Windows/Fonts/simkai.ttf",
        "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    };
    for (candidates) |p| {
        const data = std.Io.Dir.cwd().readFileAlloc(engine.io, p, engine.gpa, .unlimited) catch continue;
        const obj = engine.gpa.create(FontObj) catch return null;
        obj.* = .{ .data = data, .base_size = @max(engine.conf.font_size, 12), .filter = .linear };
        seedAscii(obj);
        cjk_fallback = obj;
        log.info("font: using system fallback {s} for non-ASCII text", .{p});
        return obj;
    }
    return null;
}

fn seedAscii(obj: *FontObj) void {
    var cp: i32 = 32;
    while (cp < 127) : (cp += 1) obj.codepoints.put(engine.gpa, cp, {}) catch {};
}

pub fn loadFromVfs(path: []const u8, size: i32) !FontObj {
    const data = try engine.vfs.read(path);
    var obj: FontObj = .{ .data = data, .base_size = size, .path = engine.dupe(path) };
    obj.filter = engine.conf.filter;
    seedAscii(&obj);
    obj.rebuild();
    return obj;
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
pub fn measure(f: *FontObj, text: [:0]const u8, size: f32) rl.Vector2 {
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
    ff.ensure(text);
    return rl.measureTextEx(ff.raylibFont(), text, size, spacingFor(ff, size));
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
        .preload = .{ "text: string", "", "Bake all glyphs of `text` now (avoids a hitch on first draw)." },
        .set_line_height = .{ "factor: number", "", "Line height as a multiple of the font size (default 1.2)." },
        .set_spacing = .{ "px: number", "", "Extra spacing between glyphs." },
        .set_filter = .{ "filter: 'nearest'|'linear'", "", "Texture filter of the glyph atlas." },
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
        self.obj.ensure(text);
    }
    fn setLineHeight(self: *Font, f: f32) void {
        self.obj.line_height = f;
    }
    fn setSpacing(self: *Font, px: f32) void {
        self.obj.spacing = px;
    }
    fn setFilter(self: *Font, f: engine.Filter) void {
        self.obj.filter = f;
        if (self.obj.loaded and engine.canDraw()) rl.setTextureFilter(self.obj.font.texture, if (f == .nearest) .point else .bilinear);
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
        obj.rebuild();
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
