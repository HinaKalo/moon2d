//! moon.gfx — immediate-mode 2D drawing on top of raylib.
//!
//! The game draws into a virtual-resolution canvas (conf.width x conf.height) which is scaled to the
//! window at the end of the frame (pixel-perfect integer scaling by default), optionally through a
//! post-processing shader chain. All state (color, font, blend, shader, canvas, transform) is explicit
//! and resets at the start of every frame.
const std = @import("std");
const util = @import("../core/util.zig");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const font = @import("font.zig");
const aseprite = @import("../core/aseprite.zig");

const Color = bind.Color;
const Vec2 = bind.Vec2;
const Rect = bind.Rect;

pub const lua_name = "gfx";
pub const lua_types = .{ Image, Canvas, Shader, Batch, font.Font };

// ================================================================ texture pool
pub const Tex = struct {
    tex: rl.Texture2D = std.mem.zeroes(rl.Texture2D),
    rt: ?rl.RenderTexture2D = null,
    w: i32 = 0,
    h: i32 = 0,
    path: ?[]const u8 = null,
    refs: u32 = 0,
    alive: bool = false,
    filter: engine.Filter = .nearest,

    fn release(self: *Tex) void {
        if (engine.canDraw()) {
            if (self.rt) |rt| rl.unloadRenderTexture(rt) else if (self.tex.id != 0) rl.unloadTexture(self.tex);
        }
        if (self.path) |p| engine.gpa.free(p);
        self.* = .{};
    }
};

// Room VMs on server threads load images too (sprite sizes, atlases), so the pool is shared
// between threads: slots live in fixed-size blocks that never move (a `tex(slot)` pointer stays
// valid while other threads add slots), and every change to the pool happens under `pool_mutex`.
const block_len = 256;
const max_blocks = 256;
var blocks: [max_blocks]?*[block_len]Tex = @splat(null);
var slot_count: u32 = 0;
var free_slots: std.ArrayList(u32) = .empty;
var by_path: std.StringHashMapUnmanaged(u32) = .empty;
var pool_mutex: std.Io.Mutex = .init;

fn lockPool() void {
    pool_mutex.lockUncancelable(engine.io);
}

fn unlockPool() void {
    pool_mutex.unlock(engine.io);
}

/// A free slot, reset to an empty Tex. Caller holds the pool lock.
fn allocSlotLocked() !u32 {
    if (free_slots.pop()) |s| {
        tex(s).* = .{};
        return s;
    }
    const b = slot_count / block_len;
    if (b >= max_blocks) return error.TooManyTextures;
    if (blocks[b] == null) {
        const blk = try engine.gpa.create([block_len]Tex);
        blk.* = @splat(.{});
        blocks[b] = blk;
    }
    const s = slot_count;
    slot_count += 1;
    return s;
}

fn allocSlot() !u32 {
    lockPool();
    defer unlockPool();
    return allocSlotLocked();
}

pub fn tex(slot: u32) *Tex {
    return &blocks[slot / block_len].?[slot % block_len];
}

fn retain(slot: u32) void {
    lockPool();
    defer unlockPool();
    tex(slot).refs += 1;
}

fn releaseSlot(slot: u32) void {
    lockPool();
    defer unlockPool();
    var t = tex(slot);
    if (!t.alive) return;
    if (t.refs > 1) {
        t.refs -= 1;
        return;
    }
    if (t.path) |p| _ = by_path.remove(p);
    t.release(); // frees t.path
    free_slots.append(engine.gpa, slot) catch {};
}

fn extOf(path: []const u8) [:0]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return ".png";
    var buf: [16]u8 = undefined;
    const ext = path[dot..];
    if (ext.len >= buf.len) return ".png";
    for (ext, 0..) |ch, i| buf[i] = std.ascii.toLower(ch);
    inline for (.{ ".png", ".jpg", ".jpeg", ".bmp", ".tga", ".gif", ".qoi" }) |known| {
        if (std.mem.eql(u8, buf[0..ext.len], known)) return known;
    }
    return ".png";
}

fn uploadImage(t: *Tex, img: rl.Image) !void {
    t.w = img.width;
    t.h = img.height;
    if (engine.canDraw()) {
        t.tex = try rl.loadTextureFromImage(img);
        applyFilter(t.tex, t.filter);
    }
}

fn applyFilter(texture: rl.Texture2D, f: engine.Filter) void {
    rl.setTextureFilter(texture, if (f == .nearest) .point else .bilinear);
}

fn loadImageFile(path: []const u8) !rl.Image {
    const data = try engine.vfs.read(path);
    defer engine.gpa.free(data);
    return rl.loadImageFromMemory(extOf(path), data);
}

/// Load (or fetch from cache) a texture by path. Returns the slot with one reference taken.
pub fn loadTexture(path: []const u8, filter: ?engine.Filter) !u32 {
    {
        lockPool();
        defer unlockPool();
        if (by_path.get(path)) |slot| {
            tex(slot).refs += 1;
            return slot;
        }
    }
    const img = try loadImageFile(path);
    defer rl.unloadImage(img);
    lockPool();
    defer unlockPool();
    // another thread may have loaded the same file meanwhile
    if (by_path.get(path)) |slot| {
        tex(slot).refs += 1;
        return slot;
    }
    const slot = try allocSlotLocked();
    errdefer free_slots.append(engine.gpa, slot) catch {};
    const t = tex(slot);
    t.* = .{ .alive = true, .refs = 1, .filter = filter orelse engine.conf.filter };
    try uploadImage(t, img);
    t.path = try engine.gpa.dupe(u8, path);
    try by_path.put(engine.gpa, t.path.?, slot);
    return slot;
}

/// Take an extra reference on a texture slot.
pub fn retainTexture(slot: u32) void {
    retain(slot);
}

/// Drop one reference taken by loadTexture.
pub fn releaseTexture(slot: u32) void {
    releaseSlot(slot);
}

/// Current draw tint (for modules that draw on behalf of Lua).
pub fn currentColor() Color {
    return cur_color;
}

pub fn onFileChanged(path: []const u8) void {
    const slot = blk: {
        lockPool();
        defer unlockPool();
        break :blk by_path.get(path) orelse return;
    };
    const t = tex(slot);
    const img = loadImageFile(path) catch |e| {
        log.warn("reload {s}: {s}", .{ path, @errorName(e) });
        return;
    };
    defer rl.unloadImage(img);
    if (engine.canDraw() and t.tex.id != 0) rl.unloadTexture(t.tex);
    uploadImage(t, img) catch return;
    log.info("reloaded image {s}", .{path});
}

// ================================================================ Lua types
pub const Image = struct {
    pub const lua_meta = "moon.Image";
    slot: u32,

    pub const lua_methods = .{
        .width = width,
        .height = height,
        .size = size,
        .set_filter = setFilter,
        .set_wrap = setWrap,
        .replace = replacePixels,
        .path = path,
    };
    pub const lua_docs = .{
        .width = .{ "", "integer", "Width in pixels." },
        .height = .{ "", "integer", "Height in pixels." },
        .size = .{ "", "integer, integer", "Width and height." },
        .set_filter = .{ "filter: 'nearest'|'linear'", "", "Sampling filter." },
        .set_wrap = .{ "wrap: 'clamp'|'repeat'|'mirror_repeat'", "", "Wrap mode for texture coordinates outside 0..1." },
        .replace = .{ "rgba: string", "", "Replace all pixels with raw RGBA bytes (#rgba == w*h*4)." },
        .path = .{ "", "string?", "File the image was loaded from." },
    };

    fn width(self: *Image) i32 {
        return tex(self.slot).w;
    }
    fn height(self: *Image) i32 {
        return tex(self.slot).h;
    }
    fn size(self: *Image) struct { i32, i32 } {
        return .{ tex(self.slot).w, tex(self.slot).h };
    }
    fn setFilter(self: *Image, f: engine.Filter) void {
        var t = tex(self.slot);
        t.filter = f;
        if (engine.canDraw()) applyFilter(t.tex, f);
    }
    fn setWrap(self: *Image, w: rl.TextureWrap) void {
        if (engine.canDraw()) rl.setTextureWrap(tex(self.slot).tex, w);
    }
    fn replacePixels(self: *Image, pixels: []const u8) !void {
        const t = tex(self.slot);
        const need: usize = @intCast(t.w * t.h * 4);
        if (pixels.len != need) return bind.fail("expected {d} bytes, got {d}", .{ need, pixels.len });
        if (engine.canDraw()) rl.updateTexture(t.tex, pixels.ptr);
    }
    fn path(self: *Image) ?[]const u8 {
        return tex(self.slot).path;
    }
    pub fn luaGc(self: *Image) void {
        releaseSlot(self.slot);
    }
};

pub const Canvas = struct {
    pub const lua_meta = "moon.Canvas";
    slot: u32,

    pub const lua_methods = .{
        .width = width,
        .height = height,
        .size = size,
        .set_filter = setFilter,
        .render = render,
        .save = savePng,
    };
    pub const lua_docs = .{
        .width = .{ "", "integer", "Width in pixels." },
        .height = .{ "", "integer", "Height in pixels." },
        .size = .{ "", "integer, integer", "Width and height." },
        .set_filter = .{ "filter: 'nearest'|'linear'", "", "Sampling filter when the canvas is drawn." },
        .render = .{ "fn: fun(), clear?: color", "", "Draw into the canvas: sets it as target, optionally clears, calls fn, restores the previous target." },
        .save = .{ "path: string", "boolean", "Write the canvas as PNG into the save directory." },
    };

    fn width(self: *Canvas) i32 {
        return tex(self.slot).w;
    }
    fn height(self: *Canvas) i32 {
        return tex(self.slot).h;
    }
    fn size(self: *Canvas) struct { i32, i32 } {
        return .{ tex(self.slot).w, tex(self.slot).h };
    }
    fn setFilter(self: *Canvas, f: engine.Filter) void {
        var t = tex(self.slot);
        t.filter = f;
        if (engine.canDraw()) applyFilter(t.tex, f);
    }
    fn render(l: *c.State, self: *Canvas, f: bind.Function, clear_col: ?Color) bind.Pushed {
        pushTarget(self.slot);
        if (clear_col) |col| if (engine.canDraw()) rl.clearBackground(col);
        c.lua_pushvalue(l, f.idx);
        const st = c.lua_pcall(l, 0, 0, 0);
        popTarget();
        if (st != c.OK) c.lua_error(l);
        return .{ .n = 0 };
    }
    fn savePng(self: *Canvas, p: []const u8) bool {
        return saveTexturePng(self.slot, p, true);
    }
    pub fn luaGc(self: *Canvas) void {
        releaseSlot(self.slot);
    }
};

pub const Shader = struct {
    pub const lua_meta = "moon.Shader";
    idx: u32,

    pub const lua_methods = .{
        .send = send,
        .send_int = sendInt,
        .has = has,
    };
    pub const lua_docs = .{
        .send = .{ "name: string, ...: number|moon.Image|moon.Canvas|number[]", "", "Set a uniform: 1-4 numbers (float..vec4), an array table (float[]), or a texture." },
        .send_int = .{ "name: string, ...: integer", "", "Set an int/ivec uniform." },
        .has = .{ "name: string", "boolean", "Whether the uniform exists (unused uniforms are optimized away)." },
    };

    fn loc(self: *Shader, name: [:0]const u8) i32 {
        if (!engine.canDraw()) return -1;
        return rl.getShaderLocation(shaders.items[self.idx].sh, name);
    }
    fn has(self: *Shader, name: [:0]const u8) bool {
        return self.loc(name) >= 0;
    }
    fn send(l: *c.State, self: *Shader, name: [:0]const u8, rest: bind.Rest) void {
        if (!engine.canDraw()) return;
        const sh = shaders.items[self.idx].sh;
        const location = rl.getShaderLocation(sh, name);
        if (location < 0) return;
        // Draws are batched: flush what was drawn with the old uniform values first, so sprites
        // drawn before and after this call can use different values (e.g. per-sprite hit flash).
        rl.gl.rlDrawRenderBatchActive();
        if (rest.count == 0) bind.raise(l, "send: missing value for '{s}'", .{name});
        const first = rest.first;
        if (bind.testUser(l, Image, first)) |img| {
            rl.setShaderValueTexture(sh, location, tex(img.slot).tex);
            return;
        }
        if (bind.testUser(l, Canvas, first)) |cv| {
            rl.setShaderValueTexture(sh, location, tex(cv.slot).tex);
            return;
        }
        if (c.lua_type(l, first) == c.TTABLE) {
            var vals: [256]f32 = undefined;
            const n: usize = @intCast(@min(c.lua_rawlen(l, first), vals.len));
            for (0..n) |i| {
                _ = c.lua_rawgeti(l, first, @intCast(i + 1));
                vals[i] = @floatCast(c.lua_tonumberx(l, -1, null));
                c.lua_pop(l, 1);
            }
            rl.setShaderValueV(sh, location, &vals, .float, @intCast(n));
            return;
        }
        if (c.lua_type(l, first) == c.TBOOLEAN) {
            const v: i32 = c.lua_toboolean(l, first);
            rl.setShaderValue(sh, location, &v, .int);
            return;
        }
        var v: [4]f32 = .{ 0, 0, 0, 0 };
        const n: usize = @intCast(@min(rest.count, 4));
        for (0..n) |i| v[i] = @floatCast(c.luaL_checknumber(l, first + @as(c_int, @intCast(i))));
        const kind: rl.ShaderUniformDataType = switch (n) {
            1 => .float,
            2 => .vec2,
            3 => .vec3,
            else => .vec4,
        };
        rl.setShaderValue(sh, location, &v, kind);
    }
    fn sendInt(l: *c.State, self: *Shader, name: [:0]const u8, rest: bind.Rest) void {
        if (!engine.canDraw()) return;
        const sh = shaders.items[self.idx].sh;
        const location = rl.getShaderLocation(sh, name);
        if (location < 0) return;
        // Draws are batched: flush what was drawn with the old uniform values first, so sprites
        // drawn before and after this call can use different values (e.g. per-sprite hit flash).
        rl.gl.rlDrawRenderBatchActive();
        var v: [4]i32 = .{ 0, 0, 0, 0 };
        const n: usize = @intCast(std.math.clamp(rest.count, 1, 4));
        for (0..n) |i| v[i] = @intCast(c.luaL_checkinteger(l, rest.first + @as(c_int, @intCast(i))));
        const kind: rl.ShaderUniformDataType = switch (n) {
            1 => .int,
            2 => .ivec2,
            3 => .ivec3,
            else => .ivec4,
        };
        rl.setShaderValue(sh, location, &v, kind);
    }
    pub fn luaGc(self: *Shader) void {
        var e = &shaders.items[self.idx];
        if (e.refs > 1) {
            e.refs -= 1;
            return;
        }
        if (engine.canDraw() and e.sh.id != 0) rl.unloadShader(e.sh);
        e.* = .{};
        shader_free.append(engine.gpa, self.idx) catch {};
        // drop from post chain if present
        var i: usize = 0;
        while (i < post_chain.items.len) {
            if (post_chain.items[i] == self.idx) _ = post_chain.orderedRemove(i) else i += 1;
        }
        if (current_shader == self.idx) current_shader = null;
    }
};

const ShaderEntry = struct {
    sh: rl.Shader = .{ .id = 0, .locs = null },
    refs: u32 = 0,
    loc_time: i32 = -1,
    loc_res: i32 = -1,
};
var shaders: std.ArrayList(ShaderEntry) = .empty;
var shader_free: std.ArrayList(u32) = .empty;

pub const Batch = struct {
    pub const lua_meta = "moon.Batch";
    data: *BatchData,

    pub const lua_methods = .{
        .add = add,
        .add_quad = addQuad,
        .set = set,
        .color = color,
        .clear = clear,
        .count = count,
        .draw = draw,
        .set_quad = setQuad,
        .set_tint = setTint,
        .remove = remove,
        .draw_view = drawView,
    };
    pub const lua_docs = .{
        .set_quad = .{ "i: integer, qx: number, qy: number, qw: number, qh: number", "", "Change the source rectangle of a sprite (animation frames)." },
        .set_tint = .{ "i: integer, c: color", "", "Change the tint of one sprite." },
        .remove = .{ "i: integer", "integer", "Remove a sprite by moving the last one into its place; returns the index that moved (0 if none)." },
        .draw_view = .{ "x: number, y: number, w: number, h: number, ox?: number, oy?: number", "integer", "Draw only sprites whose position lies within the rectangle grown by their size (camera culling); returns how many were drawn." },
        .add = .{ "x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number", "integer", "Add a sprite using the whole image; returns its index." },
        .add_quad = .{ "qx: number, qy: number, qw: number, qh: number, x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number", "integer", "Add a sub-rectangle sprite; returns its index." },
        .set = .{ "i: integer, x: number, y: number, r?: number, sx?: number, sy?: number", "", "Move/transform an existing sprite." },
        .color = .{ "c: color", "", "Tint used by subsequent add calls." },
        .clear = .{ "", "", "Remove all sprites." },
        .count = .{ "", "integer", "Number of sprites." },
        .draw = .{ "x?: number, y?: number", "", "Draw all sprites with an optional offset." },
    };

    fn add(self: *Batch, x: f32, y: f32, r: ?f32, sx: ?f32, sy: ?f32, ox: ?f32, oy: ?f32) !i64 {
        const t = tex(self.data.slot);
        return self.data.push(.{
            .src = .{ .x = 0, .y = 0, .width = @floatFromInt(t.w), .height = @floatFromInt(t.h) },
            .x = x,
            .y = y,
            .r = r orelse 0,
            .sx = sx orelse 1,
            .sy = sy orelse (sx orelse 1),
            .ox = ox orelse 0,
            .oy = oy orelse 0,
            .col = self.data.tint,
        });
    }
    fn addQuad(self: *Batch, qx: f32, qy: f32, qw: f32, qh: f32, x: f32, y: f32, r: ?f32, sx: ?f32, sy: ?f32, ox: ?f32, oy: ?f32) !i64 {
        return self.data.push(.{
            .src = .{ .x = qx, .y = qy, .width = qw, .height = qh },
            .x = x,
            .y = y,
            .r = r orelse 0,
            .sx = sx orelse 1,
            .sy = sy orelse (sx orelse 1),
            .ox = ox orelse 0,
            .oy = oy orelse 0,
            .col = self.data.tint,
        });
    }
    fn set(self: *Batch, i: i64, x: f32, y: f32, r: ?f32, sx: ?f32, sy: ?f32) !void {
        if (i < 1 or i > self.data.items.items.len) return bind.fail("index {d} out of range", .{i});
        var it = &self.data.items.items[@intCast(i - 1)];
        it.x = x;
        it.y = y;
        if (r) |v| it.r = v;
        if (sx) |v| it.sx = v;
        if (sy) |v| it.sy = v else if (sx) |v| it.sy = v;
    }
    fn color(self: *Batch, col: Color) void {
        self.data.tint = col;
    }
    fn item(self: *Batch, i: i64) !*BatchItem {
        if (i < 1 or i > self.data.items.items.len) return bind.fail("index {d} out of range", .{i});
        return &self.data.items.items[@intCast(i - 1)];
    }
    fn setQuad(self: *Batch, i: i64, qx: f32, qy: f32, qw: f32, qh: f32) !void {
        (try self.item(i)).src = .{ .x = qx, .y = qy, .width = qw, .height = qh };
    }
    fn setTint(self: *Batch, i: i64, col: Color) !void {
        (try self.item(i)).col = col;
    }
    fn remove(self: *Batch, i: i64) !i64 {
        _ = try self.item(i);
        const last: i64 = @intCast(self.data.items.items.len);
        _ = self.data.items.swapRemove(@intCast(i - 1));
        return if (last == i) 0 else last;
    }
    fn drawView(self: *Batch, x: f32, y: f32, w: f32, h: f32, ox: ?f32, oy: ?f32) usize {
        const dx = ox orelse 0;
        const dy = oy orelse 0;
        var n: usize = 0;
        const can = engine.canDraw();
        const t = tex(self.data.slot);
        for (self.data.items.items) |it| {
            const px = it.x + dx;
            const py = it.y + dy;
            const ext = @max(it.src.width * @abs(it.sx), it.src.height * @abs(it.sy));
            if (px + ext < x or py + ext < y or px - ext > x + w or py - ext > y + h) continue;
            n += 1;
            if (can) drawTex(t, it.src, px, py, it.r, it.sx, it.sy, it.ox, it.oy, it.col);
        }
        return n;
    }
    fn clear(self: *Batch) void {
        self.data.items.clearRetainingCapacity();
    }
    fn count(self: *Batch) usize {
        return self.data.items.items.len;
    }
    fn draw(self: *Batch, x: ?f32, y: ?f32) void {
        if (!engine.canDraw()) return;
        const t = tex(self.data.slot);
        const dx = x orelse 0;
        const dy = y orelse 0;
        for (self.data.items.items) |it| {
            drawTex(t, it.src, it.x + dx, it.y + dy, it.r, it.sx, it.sy, it.ox, it.oy, it.col);
        }
    }
    pub fn luaGc(self: *Batch) void {
        releaseSlot(self.data.slot);
        self.data.items.deinit(engine.gpa);
        engine.gpa.destroy(self.data);
    }
};

const BatchItem = struct { src: Rect, x: f32, y: f32, r: f32, sx: f32, sy: f32, ox: f32, oy: f32, col: Color };
const BatchData = struct {
    slot: u32,
    tint: Color = rl.Color.white,
    items: std.ArrayList(BatchItem) = .empty,

    fn push(self: *BatchData, it: BatchItem) !i64 {
        try self.items.append(engine.gpa, it);
        return @intCast(self.items.items.len);
    }
};

// ================================================================ draw state
var cur_color: Color = rl.Color.white;
var line_width: f32 = 1;
var cur_font: ?*font.FontObj = null;
var cur_font_ref: bind.Ref = .{};
/// The VM that owns cur_font_ref (drawing is main-thread only; other VMs must not release it).
var cur_font_vm: ?*c.State = null;
var current_shader: ?u32 = null;
var cur_blend: rl.BlendMode = .alpha;
var matrix_depth: i32 = 0;
var target_stack: [16]?u32 = undefined; // null = main canvas / screen
var target_depth: usize = 0;
var clip_active = false;
var in_overlay = false;
var clip_rect: [4]f32 = .{ 0, 0, 0, 0 };

/// CPU mirror of the current 2D transform (rlgl keeps its own; this one lets deferred text know
/// where it lands on the canvas). Columns (a, b) and (c, d), translation (tx, ty).
const Affine = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,

    fn apply(m: Affine, x: f32, y: f32) [2]f32 {
        return .{ m.a * x + m.c * y + m.tx, m.b * x + m.d * y + m.ty };
    }
    fn scaleFactor(m: Affine) f32 {
        return @sqrt(@abs(m.a * m.d - m.b * m.c));
    }
    fn angle(m: Affine) f32 {
        return std.math.atan2(m.b, m.a);
    }
    fn translate(m: *Affine, x: f32, y: f32) void {
        m.tx += m.a * x + m.c * y;
        m.ty += m.b * x + m.d * y;
    }
    fn scale(m: *Affine, sx: f32, sy: f32) void {
        m.a *= sx;
        m.b *= sx;
        m.c *= sy;
        m.d *= sy;
    }
    fn rotate(m: *Affine, r: f32) void {
        const cs = @cos(r);
        const sn = @sin(r);
        const a = m.a * cs + m.c * sn;
        const b = m.b * cs + m.d * sn;
        const cc = -m.a * sn + m.c * cs;
        const d = -m.b * sn + m.d * cs;
        m.a = a;
        m.b = b;
        m.c = cc;
        m.d = d;
    }
};
var xf: Affine = .{};
var xf_stack: [64]Affine = undefined;

/// Text queued by print() while conf.hires_text is on; drawn after the canvas at window resolution.
const DeferredText = struct {
    rf: *font.FontObj,
    lines: []const [:0]const u8,
    /// canvas pixels (the current transform already applied)
    x: f32,
    y: f32,
    /// window pixels
    size: f32,
    lh: f32,
    box: f32,
    ow: f32,
    al: Align,
    r: f32,
    col: Color,
    outline: ?Color,
    /// canvas pixels
    clip: ?[4]f32,
};
var deferred: std.ArrayList(DeferredText) = .empty;
var defer_arena_state: ?std.heap.ArenaAllocator = null;
var frame_time: f32 = 0;

// main canvas & presentation
var main_rt: ?rl.RenderTexture2D = null;
var post_rt: [2]?rl.RenderTexture2D = .{ null, null };
var post_chain: std.ArrayList(u32) = .empty;
pub var view_x: f32 = 0;
pub var view_y: f32 = 0;
pub var view_sx: f32 = 1;
pub var view_sy: f32 = 1;
pub var clear_color: Color = rl.Color.black;
pub var letterbox_color: Color = rl.Color.black;

pub fn virtualW() i32 {
    if (engine.conf.scale_mode == .none and engine.canDraw()) return rl.getScreenWidth();
    return engine.conf.width;
}
pub fn virtualH() i32 {
    if (engine.conf.scale_mode == .none and engine.canDraw()) return rl.getScreenHeight();
    return engine.conf.height;
}

fn currentFont() *font.FontObj {
    return cur_font orelse font.defaultFont();
}

// ================================================================ core draw helpers
fn sign(v: f32) f32 {
    return if (v < 0) -1 else 1;
}

// per-frame counters for moon.prof: sprites submitted and texture changes between them (each change
// ends a GPU batch)
var stat_sprites: u32 = 0;
var stat_switches: u32 = 0;
var stat_last_tex: u32 = 0;
var last_sprites: u32 = 0;
var last_switches: u32 = 0;

pub fn drawTex(t: *const Tex, src_in: Rect, x: f32, y: f32, r: f32, sx: f32, sy: f32, ox: f32, oy: f32, col: Color) void {
    stat_sprites += 1;
    if (t.tex.id != stat_last_tex) {
        stat_switches += 1;
        stat_last_tex = t.tex.id;
    }
    var src = src_in;
    const w = src.width * @abs(sx);
    const h = src.height * @abs(sy);
    if (t.rt != null) {
        // render textures are stored upside down
        src.y = @as(f32, @floatFromInt(t.h)) - (src.y + src.height);
        src.height = -src.height;
    }
    src.width *= sign(sx);
    src.height *= sign(sy);
    rl.drawTexturePro(t.tex, src, .{ .x = x, .y = y, .width = w, .height = h }, .{ .x = ox * @abs(sx), .y = oy * @abs(sy) }, std.math.radiansToDegrees(r), col);
}

const Drawable = struct { t: *Tex, slot: u32 };

fn drawableAt(l: *c.State, idx: c_int) Drawable {
    if (bind.testUser(l, Image, idx)) |img| return .{ .t = tex(img.slot), .slot = img.slot };
    if (bind.testUser(l, Canvas, idx)) |cv| return .{ .t = tex(cv.slot), .slot = cv.slot };
    bind.raise(l, "bad argument #{d}: expected moon.Image or moon.Canvas, got {s}", .{ idx, bind.typeName(l, idx) });
}

fn optNum(l: *c.State, idx: c_int, def: f32) f32 {
    if (c.lua_isnoneornil(l, idx)) return def;
    return @floatCast(c.luaL_checknumber(l, idx));
}

// ================================================================ Lua API
pub const lua_api = .{
    .image = image,
    .new_image = newImage,
    .atlas = atlas,
    .frame_stats = frameStats,
    .aseprite = asepriteLoad,
    .canvas = canvas,
    .shader = shader,
    .batch = batch,
    .font = loadFont,

    .clear = clearTarget,
    .set_color = setColor,
    .get_color = getColor,
    .rgba = rgbaFn,
    .hsl = hsl,
    .line_width = lineWidth,
    .set_font = setFont,
    .get_font = getFont,
    .blend = blend,
    .set_shader = setShader,
    .set_canvas = setCanvas,
    .clip = clip,

    .push = push,
    .pop = pop,
    .translate = translate,
    .rotate = rotate,
    .scale = scale,
    .origin = origin,

    .draw = drawImage,
    .draw_quad = drawQuad,
    .rect = rect,
    .circle = circle,
    .ellipse = ellipse,
    .arc = arc,
    .line = line,
    .polygon = polygon,
    .triangle = triangle,
    .point = point,
    .gradient = gradient,
    .print = print,
    .text_size = textSize,
    .wrap = wrapText,

    .width = vWidth,
    .height = vHeight,
    .dimensions = dimensions,
    .set_post = setPost,
    .set_clear_color = setClearColor,
    .screenshot = screenshot,
    .to_virtual = toVirtual,
    .view = view,
    .ui_begin = uiBegin,
    .ui_end = uiEnd,
};

pub const lua_docs = .{
    .image = .{ "path: string, opts?: {filter?: 'nearest'|'linear'}", "moon.Image", "Load an image (cached by path, hot-reloaded on change)." },
    .new_image = .{ "w: integer, h: integer, rgba?: string|fun(x: integer, y: integer): color", "moon.Image", "Create an image from raw RGBA bytes or a per-pixel function." },
    .frame_stats = .{ "", "integer, integer", "Sprites drawn in the last frame and how often the texture changed between them (each change splits a GPU batch; atlases keep it low)." },
    .atlas = .{ "images: moon.Image[], opts?: {padding?: integer, max_width?: integer}", "moon.Image, {x: integer, y: integer, w: integer, h: integer}[]", "Pack images into one texture (shelf packing, tallest first) so sprites from all of them draw in one batch. Returns the atlas and where each input image landed (same order). The same images give the same layout everywhere (the pixels are copied only where there is a GPU)." },
    .aseprite = .{ "path: string", "{image: moon.Image, width: integer, height: integer, frames: {x: integer, y: integer, w: integer, h: integer, duration: number}[], tags: {name: string, from: integer, to: integer, direction: string, ['repeat']: integer}[], slices: {name: string, x: integer, y: integer, w: integer, h: integer, center?: integer[], pivot?: integer[]}[]}", "Load an .aseprite/.ase file directly: visible layers composited into a sprite sheet image, frame rectangles and durations (seconds), tags (1-based frames; direction forward|reverse|pingpong|pingpong_reverse) and slices (first key; 9-slice center and pivot)." },
    .canvas = .{ "w: integer, h: integer, opts?: {filter?: 'nearest'|'linear'}", "moon.Canvas", "Create an off-screen render target." },
    .shader = .{ "source: string", "moon.Shader", "Create a pixel shader. Write `vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px)`; full GLSL (with #version) is used as is. Uniforms moon_time and moon_resolution are provided." },
    .batch = .{ "img: moon.Image|moon.Canvas", "moon.Batch", "Sprite batch: many sprites of one texture, drawn in a single call from Zig." },
    .font = .{ "path: string, size?: integer", "moon.Font", "Load a TTF/OTF font. Glyphs (including CJK) are baked on demand." },
    .clear = .{ "c?: color", "", "Clear the current target (default: the clear color)." },
    .set_color = .{ "c: color", "", "Tint for subsequent drawing." },
    .get_color = .{ "", "integer", "Current tint as 0xRRGGBBAA." },
    .rgba = .{ "r: number, g: number, b: number, a?: number", "integer", "Pack 0..1 components into 0xRRGGBBAA." },
    .hsl = .{ "h: number, s: number, l: number, a?: number", "integer", "Color from hue (0..1), saturation, lightness." },
    .line_width = .{ "w?: number", "number", "Set (and return) the width used by line shapes." },
    .set_font = .{ "f?: moon.Font", "", "Font for print (nil = default font)." },
    .get_font = .{ "", "moon.Font?", "Current font set with set_font." },
    .blend = .{ "mode: 'alpha'|'add'|'multiply'|'add_colors'|'subtract'|'premultiplied'|'replace'", "", "Blend mode for subsequent drawing." },
    .set_shader = .{ "sh?: moon.Shader", "", "Shader for subsequent drawing (nil = default)." },
    .set_canvas = .{ "cv?: moon.Canvas", "", "Draw into a canvas (nil = back to the main canvas). Resets the transform." },
    .clip = .{ "x?: number, y?: number, w?: number, h?: number", "", "Scissor rectangle in target pixels; no arguments disables clipping." },
    .push = .{ "", "", "Push the transform." },
    .pop = .{ "", "", "Pop the transform." },
    .translate = .{ "x: number, y: number", "", "Translate subsequent drawing." },
    .rotate = .{ "r: number", "", "Rotate (radians)." },
    .scale = .{ "sx: number, sy?: number", "", "Scale." },
    .origin = .{ "", "", "Reset the transform to identity." },
    .draw = .{ "img: moon.Image|moon.Canvas, x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number", "", "Draw a whole image. Negative scale flips. (ox, oy) is the origin in image pixels." },
    .draw_quad = .{ "img: moon.Image|moon.Canvas, qx: number, qy: number, qw: number, qh: number, x: number, y: number, r?: number, sx?: number, sy?: number, ox?: number, oy?: number", "", "Draw a sub-rectangle of an image." },
    .rect = .{ "mode: 'fill'|'line', x: number, y: number, w: number, h: number, radius?: number", "", "Rectangle, optionally rounded." },
    .circle = .{ "mode: 'fill'|'line', x: number, y: number, r: number", "", "Circle." },
    .ellipse = .{ "mode: 'fill'|'line', x: number, y: number, rx: number, ry: number", "", "Ellipse." },
    .arc = .{ "mode: 'fill'|'line', x: number, y: number, r: number, a1: number, a2: number", "", "Pie/arc between angles a1..a2 (radians)." },
    .line = .{ "x1: number, y1: number, x2: number, y2: number, ...: number", "", "Polyline through the given points (or one table of numbers)." },
    .polygon = .{ "mode: 'fill'|'line', ...: number", "", "Convex polygon from x,y pairs (or one table of numbers)." },
    .triangle = .{ "mode: 'fill'|'line', x1: number, y1: number, x2: number, y2: number, x3: number, y3: number", "", "Triangle (any winding)." },
    .point = .{ "x: number, y: number", "", "Single pixel." },
    .gradient = .{ "x: number, y: number, w: number, h: number, top: color, bottom: color, horizontal?: boolean", "", "Rectangle with a two-color gradient." },
    .print = .{ "text: any, x: number, y: number, opts?: {font?: moon.Font, size?: number, color?: color, align?: 'left'|'center'|'right', width?: number, r?: number, outline?: color, outline_size?: number}", "number", "Draw text. With `width` the text wraps; align is relative to x..x+width (or to x without width). `outline` draws an outline `outline_size` px thick (default 1, or half a canvas pixel with conf.hires_text). Glyphs are baked at the exact size drawn. Returns the height drawn." },
    .text_size = .{ "text: string, font?: moon.Font, size?: number", "number, number", "Width and height of text." },
    .wrap = .{ "text: string, width: number, font?: moon.Font, size?: number", "string[]", "Wrapped lines of text." },
    .width = .{ "", "integer", "Virtual (game) width." },
    .height = .{ "", "integer", "Virtual (game) height." },
    .dimensions = .{ "", "integer, integer", "Virtual width and height." },
    .set_post = .{ "...: moon.Shader", "", "Post-processing chain applied when the frame is presented (no arguments clears it)." },
    .set_clear_color = .{ "c: color, letterbox?: color", "", "Color the main canvas is cleared to each frame, and the letterbox bars color." },
    .screenshot = .{ "path: string", "boolean", "Save the frame as shown (canvas, hi-res text, ui layer, overlays), cropped to the game area, as PNG into the save directory." },
    .to_virtual = .{ "sx: number, sy: number", "number, number", "Convert window coordinates to virtual coordinates." },
    .view = .{ "", "number, number, number, number", "Where the game canvas sits in the window: x, y, scale_x, scale_y (for overlays drawn in window space)." },
    .ui_begin = .{ "", "", "In moon.overlay: draw in canvas coordinates straight to the window, above the canvas and its text (menus, HUD), with sharp text. End with ui_end()." },
    .ui_end = .{ "", "", "End ui_begin()." },
};

// ---------------------------------------------------------------- resources
const ImageOpts = struct { filter: ?engine.Filter = null };

fn image(p: []const u8, opts: ?ImageOpts) !Image {
    const o = opts orelse ImageOpts{};
    const slot = loadTexture(p, o.filter) catch |e| return bind.fail("cannot load '{s}' ({s})", .{ p, @errorName(e) });
    return .{ .slot = slot };
}

fn asepriteLoad(l: *c.State, p: []const u8) !bind.Pushed {
    const data = engine.vfs.read(p) catch |e| return bind.fail("cannot read '{s}' ({s})", .{ p, @errorName(e) });
    defer engine.gpa.free(data);
    var spr = aseprite.decode(engine.gpa, data) catch |e| return bind.fail("'{s}' is not a readable Aseprite file ({s})", .{ p, @errorName(e) });
    defer spr.deinit();
    const n = spr.frames.len;
    if (n == 0) return bind.fail("'{s}' has no frames", .{p});
    const fw: usize = spr.w;
    const fh: usize = spr.h;
    const cols: usize = @max(1, @min(n, 4096 / fw));
    const rows: usize = (n + cols - 1) / cols;
    var img = rl.genImageColor(@intCast(cols * fw), @intCast(rows * fh), rl.Color.blank);
    defer rl.unloadImage(img);
    img.format = .uncompressed_r8g8b8a8;
    const pixels: [*]u8 = @ptrCast(img.data);
    const stride = cols * fw * 4;
    for (spr.frames, 0..) |f, i| {
        const ox = (i % cols) * fw;
        const oy = (i / cols) * fh;
        for (0..fh) |y| @memcpy(pixels[(oy + y) * stride + ox * 4 ..][0 .. fw * 4], f[y * fw * 4 ..][0 .. fw * 4]);
    }
    const slot = try allocSlot();
    const t = tex(slot);
    t.* = .{ .alive = true, .refs = 1, .filter = engine.conf.filter };
    try uploadImage(t, img);
    t.path = try engine.gpa.dupe(u8, p);

    c.lua_createtable(l, 0, 6);
    const res = c.lua_gettop(l);
    _ = bind.pushUser(l, Image, .{ .slot = slot });
    c.lua_setfield(l, res, "image");
    bind.setInt(l, res, "width", @intCast(fw));
    bind.setInt(l, res, "height", @intCast(fh));
    c.lua_createtable(l, @intCast(n), 0);
    for (0..n) |i| {
        c.lua_createtable(l, 0, 5);
        bind.setInt(l, -1, "x", @intCast((i % cols) * fw));
        bind.setInt(l, -1, "y", @intCast((i / cols) * fh));
        bind.setInt(l, -1, "w", @intCast(fw));
        bind.setInt(l, -1, "h", @intCast(fh));
        bind.setNum(l, -1, "duration", @as(f64, @floatFromInt(spr.durations[i])) / 1000.0);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    c.lua_setfield(l, res, "frames");
    c.lua_createtable(l, @intCast(spr.tags.len), 0);
    for (spr.tags, 0..) |tg, i| {
        c.lua_createtable(l, 0, 5);
        bind.setStr(l, -1, "name", tg.name);
        bind.setInt(l, -1, "from", @as(i64, tg.from) + 1);
        bind.setInt(l, -1, "to", @as(i64, tg.to) + 1);
        bind.setStr(l, -1, "direction", switch (tg.direction) {
            1 => "reverse",
            2 => "pingpong",
            3 => "pingpong_reverse",
            else => "forward",
        });
        bind.setInt(l, -1, "repeat", tg.repeat);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    c.lua_setfield(l, res, "tags");
    c.lua_createtable(l, @intCast(spr.slices.len), 0);
    for (spr.slices, 0..) |sl, i| {
        c.lua_createtable(l, 0, 7);
        bind.setStr(l, -1, "name", sl.name);
        if (sl.keys.len > 0) {
            const k = sl.keys[0];
            bind.setInt(l, -1, "x", k.x);
            bind.setInt(l, -1, "y", k.y);
            bind.setInt(l, -1, "w", k.w);
            bind.setInt(l, -1, "h", k.h);
            if (k.center) |cr| {
                c.lua_createtable(l, 4, 0);
                for (cr, 0..) |v, j| {
                    c.lua_pushinteger(l, v);
                    c.lua_rawseti(l, -2, @intCast(j + 1));
                }
                c.lua_setfield(l, -2, "center");
            }
            if (k.pivot) |pv| {
                c.lua_createtable(l, 2, 0);
                c.lua_pushinteger(l, pv[0]);
                c.lua_rawseti(l, -2, 1);
                c.lua_pushinteger(l, pv[1]);
                c.lua_rawseti(l, -2, 2);
                c.lua_setfield(l, -2, "pivot");
            }
        }
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    c.lua_setfield(l, res, "slices");
    return .{ .n = 1 };
}

fn newImage(l: *c.State, w: i32, h: i32, src: bind.Index) !Image {
    if (w <= 0 or h <= 0 or w > 16384 or h > 16384) return bind.fail("invalid size {d}x{d}", .{ w, h });
    var img = rl.genImageColor(w, h, rl.Color.blank);
    defer rl.unloadImage(img);
    const pixels: [*]u8 = @ptrCast(img.data);
    const n: usize = @intCast(w * h * 4);
    switch (c.lua_type(l, src.idx)) {
        c.TSTRING => {
            const s = bind.toStr(l, src.idx).?;
            if (s.len != n) return bind.fail("expected {d} bytes of RGBA, got {d}", .{ n, s.len });
            @memcpy(pixels[0..n], s);
        },
        c.TFUNCTION => {
            var y: i32 = 0;
            while (y < h) : (y += 1) {
                var x: i32 = 0;
                while (x < w) : (x += 1) {
                    c.lua_pushvalue(l, src.idx);
                    c.lua_pushinteger(l, x);
                    c.lua_pushinteger(l, y);
                    c.lua_call(l, 2, 1);
                    const col = bind.toColor(l, -1) orelse rl.Color.blank;
                    c.lua_pop(l, 1);
                    const o: usize = @intCast((y * w + x) * 4);
                    pixels[o] = col.r;
                    pixels[o + 1] = col.g;
                    pixels[o + 2] = col.b;
                    pixels[o + 3] = col.a;
                }
            }
        },
        c.TNONE, c.TNIL => {},
        else => return bind.fail("pixels must be a string or function", .{}),
    }
    img.format = .uncompressed_r8g8b8a8;
    const slot = try allocSlot();
    const t = tex(slot);
    t.* = .{ .alive = true, .refs = 1, .filter = engine.conf.filter };
    try uploadImage(t, img);
    return .{ .slot = slot };
}

fn frameStats() struct { u32, u32 } {
    return .{ last_sprites, last_switches };
}

const AtlasOpts = struct { padding: i32 = 1, max_width: i32 = 2048 };

fn atlas(l: *c.State, list: bind.Table, opts: ?AtlasOpts) !bind.Pushed {
    const o = opts orelse AtlasOpts{};
    const pad = std.math.clamp(o.padding, 0, 64);
    const n: usize = @intCast(c.lua_rawlen(l, list.idx));
    if (n == 0) return bind.fail("atlas needs at least one image", .{});
    const slots = try engine.gpa.alloc(u32, n);
    defer engine.gpa.free(slots);
    for (0..n) |i| {
        _ = c.lua_rawgeti(l, list.idx, @intCast(i + 1));
        const img = bind.testUser(l, Image, -1) orelse {
            c.lua_pop(l, 1);
            return bind.fail("atlas: entry {d} is not a moon.Image", .{i + 1});
        };
        slots[i] = img.slot;
        c.lua_pop(l, 1);
    }
    // shelf packing, tallest first (ties: input order) for a layout that only depends on sizes
    const order = try engine.gpa.alloc(usize, n);
    defer engine.gpa.free(order);
    for (order, 0..) |*v, i| v.* = i;
    std.mem.sort(usize, order, slots, struct {
        fn f(sl: []u32, a: usize, b: usize) bool {
            const ha = tex(sl[a]).h;
            const hb = tex(sl[b]).h;
            if (ha != hb) return ha > hb;
            return a < b;
        }
    }.f);
    var widest: i32 = 0;
    for (slots) |sl| widest = @max(widest, tex(sl).w + pad * 2);
    const max_w = @max(widest, @min(16384, o.max_width));
    const rects = try engine.gpa.alloc([4]i32, n);
    defer engine.gpa.free(rects);
    var x: i32 = pad;
    var y: i32 = pad;
    var shelf: i32 = 0;
    var used_w: i32 = 0;
    for (order) |i| {
        const t = tex(slots[i]);
        if (x + t.w + pad > max_w) {
            x = pad;
            y += shelf + pad;
            shelf = 0;
        }
        rects[i] = .{ x, y, t.w, t.h };
        x += t.w + pad;
        used_w = @max(used_w, x);
        shelf = @max(shelf, t.h);
    }
    const aw = used_w;
    const ah = y + shelf + pad;
    if (ah > 16384) return bind.fail("atlas: images do not fit in 16384 pixels", .{});
    var dst = rl.genImageColor(aw, ah, rl.Color.blank);
    defer rl.unloadImage(dst);
    dst.format = .uncompressed_r8g8b8a8;
    if (engine.canDraw()) {
        const out: [*]u8 = @ptrCast(dst.data);
        for (0..n) |i| {
            const t = tex(slots[i]);
            if (t.rt != null or t.tex.id == 0) continue;
            var src = rl.loadImageFromTexture(t.tex) catch continue;
            defer rl.unloadImage(src);
            if (src.format != .uncompressed_r8g8b8a8) rl.imageFormat(&src, .uncompressed_r8g8b8a8);
            const in: [*]const u8 = @ptrCast(src.data);
            const r = rects[i];
            var row: i32 = 0;
            while (row < r[3]) : (row += 1) {
                const so: usize = @intCast(row * src.width * 4);
                const do: usize = @intCast(((r[1] + row) * aw + r[0]) * 4);
                const len: usize = @intCast(r[2] * 4);
                @memcpy(out[do .. do + len], in[so .. so + len]);
            }
        }
    }
    const slot = try allocSlot();
    const t = tex(slot);
    t.* = .{ .alive = true, .refs = 1, .filter = engine.conf.filter };
    try uploadImage(t, dst);
    _ = bind.pushUser(l, Image, .{ .slot = slot });
    c.lua_createtable(l, @intCast(n), 0);
    for (0..n) |i| {
        c.lua_createtable(l, 0, 4);
        bind.setInt(l, -1, "x", rects[i][0]);
        bind.setInt(l, -1, "y", rects[i][1]);
        bind.setInt(l, -1, "w", rects[i][2]);
        bind.setInt(l, -1, "h", rects[i][3]);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 2 };
}

fn canvas(w: i32, h: i32, opts: ?ImageOpts) !Canvas {
    return .{ .slot = try createCanvas(w, h, (opts orelse ImageOpts{}).filter orelse engine.conf.filter) };
}

/// Create a render-target slot (one reference). Used by Lua canvases and native modules.
pub fn createCanvas(w: i32, h: i32, filter: engine.Filter) !u32 {
    if (w <= 0 or h <= 0 or w > 16384 or h > 16384) return bind.fail("invalid size {d}x{d}", .{ w, h });
    const slot = try allocSlot();
    const t = tex(slot);
    t.* = .{ .alive = true, .refs = 1, .w = w, .h = h, .filter = filter };
    if (engine.canDraw()) {
        const rt = try rl.loadRenderTexture(w, h);
        t.rt = rt;
        t.tex = rt.texture;
        applyFilter(t.tex, t.filter);
        // start transparent
        rl.beginTextureMode(rt);
        rl.clearBackground(rl.Color.blank);
        rl.endTextureMode();
        restoreTarget();
    } else {
        t.rt = std.mem.zeroes(rl.RenderTexture2D);
    }
    return slot;
}

const glsl_330_head =
    \\#version 330
    \\in vec2 fragTexCoord;
    \\in vec4 fragColor;
    \\uniform sampler2D texture0;
    \\uniform vec4 colDiffuse;
    \\uniform float moon_time;
    \\uniform vec2 moon_resolution;
    \\out vec4 finalColor;
    \\#define texture2D texture
    \\#define Texel texture
    \\
;
const glsl_330_tail =
    \\
    \\void main() { finalColor = effect(fragColor * colDiffuse, texture0, fragTexCoord, gl_FragCoord.xy); }
    \\
;
const glsl_100_head =
    \\#version 100
    \\precision mediump float;
    \\varying vec2 fragTexCoord;
    \\varying vec4 fragColor;
    \\uniform sampler2D texture0;
    \\uniform vec4 colDiffuse;
    \\uniform float moon_time;
    \\uniform vec2 moon_resolution;
    \\#define texture texture2D
    \\#define Texel texture2D
    \\
;
const glsl_100_tail =
    \\
    \\void main() { gl_FragColor = effect(fragColor * colDiffuse, texture0, fragTexCoord, gl_FragCoord.xy); }
    \\
;

pub fn compileShader(source: []const u8) !u32 {
    var entry: ShaderEntry = .{ .refs = 1 };
    if (engine.canDraw()) {
        const full = if (std.mem.indexOf(u8, source, "#version") != null)
            try util.dupeZ(engine.gpa, source)
        else if (engine.is_web)
            try std.mem.concatWithSentinel(engine.gpa, u8, &.{ glsl_100_head, source, glsl_100_tail }, 0)
        else
            try std.mem.concatWithSentinel(engine.gpa, u8, &.{ glsl_330_head, source, glsl_330_tail }, 0);
        defer engine.gpa.free(full);
        const sh = rl.loadShaderFromMemory(null, full) catch return bind.fail("shader failed to compile (see log)", .{});
        if (!rl.isShaderValid(sh) or sh.id == rl.gl.rlGetShaderIdDefault()) return bind.fail("shader failed to compile (see log)", .{});
        entry.sh = sh;
        entry.loc_time = rl.getShaderLocation(sh, "moon_time");
        entry.loc_res = rl.getShaderLocation(sh, "moon_resolution");
    }
    const idx: u32 = if (shader_free.pop()) |i| i else blk: {
        try shaders.append(engine.gpa, .{});
        break :blk @intCast(shaders.items.len - 1);
    };
    shaders.items[idx] = entry;
    return idx;
}

fn shader(source: []const u8) !Shader {
    return .{ .idx = try compileShader(source) };
}

fn batch(l: *c.State, d: bind.Any) !Batch {
    const dr = drawableAt(l, d.idx);
    const slot = dr.slot;
    retain(slot);
    const data = try engine.gpa.create(BatchData);
    data.* = .{ .slot = slot };
    return .{ .data = data };
}

fn loadFont(p: []const u8, sz: ?i32) !font.Font {
    const obj = font.newFont(p, sz orelse engine.conf.font_size) catch |e| return bind.fail("cannot load font '{s}' ({s})", .{ p, @errorName(e) });
    return .{ .obj = obj };
}

// ---------------------------------------------------------------- state
fn clearTarget(col: ?Color) void {
    if (!engine.canDraw()) return;
    rl.clearBackground(col orelse clear_color);
}

fn setColor(col: Color) void {
    cur_color = col;
}

fn getColor() Color {
    return cur_color;
}

fn rgbaFn(r: f64, g: f64, b: f64, a: ?f64) i64 {
    const col: Color = .{ .r = unit(r), .g = unit(g), .b = unit(b), .a = unit(a orelse 1) };
    return bind.colorToU32(col);
}

fn unit(x: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255));
}

fn hsl(h: f64, s: f64, lgt: f64, a: ?f64) i64 {
    const hue = h - @floor(h);
    const q = if (lgt < 0.5) lgt * (1 + s) else lgt + s - lgt * s;
    const p = 2 * lgt - q;
    const r = hue2rgb(p, q, hue + 1.0 / 3.0);
    const g = hue2rgb(p, q, hue);
    const b = hue2rgb(p, q, hue - 1.0 / 3.0);
    return rgbaFn(r, g, b, a);
}

fn hue2rgb(p: f64, q: f64, t_in: f64) f64 {
    var t = t_in;
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6.0) return p + (q - p) * 6 * t;
    if (t < 1.0 / 2.0) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6;
    return p;
}

fn lineWidth(w: ?f32) f32 {
    if (w) |v| line_width = @max(0.1, v);
    return line_width;
}

fn setFont(l: *c.State, f: bind.Index) void {
    cur_font_ref.release(l);
    if (c.lua_isnoneornil(l, f.idx)) {
        cur_font = null;
        return;
    }
    const fo = bind.checkUser(l, font.Font, f.idx);
    cur_font = fo.obj;
    cur_font_ref = bind.Ref.create(l, f.idx);
    cur_font_vm = l;
}

fn getFont(l: *c.State) bind.Pushed {
    if (cur_font_ref.valid()) {
        _ = cur_font_ref.push(l);
    } else c.lua_pushnil(l);
    return .{ .n = 1 };
}

const BlendName = enum { alpha, add, multiply, add_colors, subtract, premultiplied, replace };

fn blend(mode: BlendName) void {
    if (!engine.canDraw()) return;
    rl.endBlendMode();
    switch (mode) {
        .alpha => rl.beginBlendMode(.alpha),
        .add => rl.beginBlendMode(.additive),
        .multiply => rl.beginBlendMode(.multiplied),
        .add_colors => rl.beginBlendMode(.add_colors),
        .subtract => rl.beginBlendMode(.subtract_colors),
        .premultiplied => rl.beginBlendMode(.alpha_premultiply),
        .replace => {
            rl.gl.rlSetBlendFactors(1, 0, 0x8006); // GL_ONE, GL_ZERO, GL_FUNC_ADD
            rl.beginBlendMode(.custom);
        },
    }
}

fn bindShader(idx: ?u32) void {
    if (!engine.canDraw()) return;
    if (idx) |i| {
        const e = shaders.items[i];
        if (e.loc_time >= 0) {
            const t: f32 = @floatCast(engine.time);
            rl.setShaderValue(e.sh, e.loc_time, &t, .float);
        }
        if (e.loc_res >= 0) {
            const res = [2]f32{ @floatFromInt(currentTargetW()), @floatFromInt(currentTargetH()) };
            rl.setShaderValue(e.sh, e.loc_res, &res, .vec2);
        }
        rl.beginShaderMode(e.sh);
    } else rl.endShaderMode();
}

fn setShader(l: *c.State, s: bind.Index) void {
    if (c.lua_isnoneornil(l, s.idx)) {
        current_shader = null;
    } else {
        current_shader = bind.checkUser(l, Shader, s.idx).idx;
    }
    bindShader(current_shader);
}

fn currentTargetW() i32 {
    if (target_depth > 0) if (target_stack[target_depth - 1]) |s| return tex(s).w;
    return virtualW();
}
fn currentTargetH() i32 {
    if (target_depth > 0) if (target_stack[target_depth - 1]) |s| return tex(s).h;
    return virtualH();
}

fn bindTarget(slot: ?u32) void {
    if (!engine.canDraw()) return;
    if (clip_active) {
        rl.endScissorMode();
        clip_active = false;
    }
    rl.endTextureMode();
    if (slot) |s| {
        rl.beginTextureMode(tex(s).rt.?);
    } else if (!in_overlay) {
        if (main_rt) |rt| rl.beginTextureMode(rt);
    }
    matrix_depth = 0;
    xf = .{};
    syncTextScale();
}

/// Re-bind whatever target is current (after creating a canvas mid-frame).
fn restoreTarget() void {
    const cur: ?u32 = if (target_depth > 0) target_stack[target_depth - 1] else null;
    bindTarget(cur);
}

pub fn pushTarget(slot: u32) void {
    if (target_depth < target_stack.len) {
        target_stack[target_depth] = slot;
        target_depth += 1;
    }
    bindTarget(slot);
}

pub fn popTarget() void {
    if (target_depth > 0) target_depth -= 1;
    restoreTarget();
}

fn setCanvas(l: *c.State, cv: bind.Index) void {
    if (c.lua_isnoneornil(l, cv.idx)) {
        target_depth = 0;
        bindTarget(null);
        return;
    }
    const canv = bind.checkUser(l, Canvas, cv.idx);
    target_depth = 0;
    pushTarget(canv.slot);
}

fn clip(x: ?f32, y: ?f32, w: ?f32, h: ?f32) void {
    if (!engine.canDraw()) return;
    if (clip_active) rl.endScissorMode();
    clip_active = false;
    if (x == null) return;
    if (ui_mode) {
        // the scissor works in window pixels
        rl.beginScissorMode(@intFromFloat(@floor(view_x + x.? * view_sx)), @intFromFloat(@floor(view_y + (y orelse 0) * view_sy)), @intFromFloat(@ceil((w orelse 0) * view_sx)), @intFromFloat(@ceil((h orelse 0) * view_sy)));
        clip_active = true;
        clip_rect = .{ @floor(x.?), @floor(y orelse 0), @ceil(w orelse 0), @ceil(h orelse 0) };
        return;
    }
    rl.beginScissorMode(@intFromFloat(@floor(x.?)), @intFromFloat(@floor(y orelse 0)), @intFromFloat(@ceil(w orelse 0)), @intFromFloat(@ceil(h orelse 0)));
    clip_active = true;
    clip_rect = .{ @floor(x.?), @floor(y orelse 0), @ceil(w orelse 0), @ceil(h orelse 0) };
}

// ---------------------------------------------------------------- transform
fn push() void {
    if (!engine.canDraw()) return;
    rl.gl.rlPushMatrix();
    if (matrix_depth >= 0 and matrix_depth < xf_stack.len) xf_stack[@intCast(matrix_depth)] = xf;
    matrix_depth += 1;
}
fn pop() void {
    if (!engine.canDraw() or matrix_depth <= 0) return;
    rl.gl.rlPopMatrix();
    matrix_depth -= 1;
    if (matrix_depth < xf_stack.len) xf = xf_stack[@intCast(matrix_depth)];
}
fn translate(x: f32, y: f32) void {
    if (!engine.canDraw()) return;
    rl.gl.rlTranslatef(x, y, 0);
    xf.translate(x, y);
}
fn rotate(r: f32) void {
    if (!engine.canDraw()) return;
    rl.gl.rlRotatef(std.math.radiansToDegrees(r), 0, 0, 1);
    xf.rotate(r);
}
fn scale(sx: f32, sy: ?f32) void {
    if (!engine.canDraw()) return;
    rl.gl.rlScalef(sx, sy orelse sx, 1);
    xf.scale(sx, sy orelse sx);
}
fn origin() void {
    if (!engine.canDraw()) return;
    while (matrix_depth > 0) : (matrix_depth -= 1) rl.gl.rlPopMatrix();
    rl.gl.rlLoadIdentity();
    xf = .{};
}

// ---------------------------------------------------------------- shapes
const Mode = enum { fill, line };

fn drawImage(l: *c.State, d: bind.Any, x: f32, y: f32) void {
    if (!engine.canDraw()) return;
    const dr = drawableAt(l, d.idx);
    const sx = optNum(l, 5, 1);
    const src: Rect = .{ .x = 0, .y = 0, .width = @floatFromInt(dr.t.w), .height = @floatFromInt(dr.t.h) };
    drawTex(dr.t, src, x, y, optNum(l, 4, 0), sx, optNum(l, 6, sx), optNum(l, 7, 0), optNum(l, 8, 0), cur_color);
}

fn drawQuad(l: *c.State, d: bind.Any, qx: f32, qy: f32, qw: f32, qh: f32, x: f32, y: f32) void {
    if (!engine.canDraw()) return;
    const dr = drawableAt(l, d.idx);
    const sx = optNum(l, 9, 1);
    drawTex(dr.t, .{ .x = qx, .y = qy, .width = qw, .height = qh }, x, y, optNum(l, 8, 0), sx, optNum(l, 10, sx), optNum(l, 11, 0), optNum(l, 12, 0), cur_color);
}

fn rect(mode: Mode, x: f32, y: f32, w: f32, h: f32, radius: ?f32) void {
    if (!engine.canDraw()) return;
    const r: Rect = .{ .x = x, .y = y, .width = w, .height = h };
    if (radius) |rad| if (rad > 0) {
        const roundness = std.math.clamp(rad * 2 / @max(1, @min(w, h)), 0, 1);
        if (mode == .fill) rl.drawRectangleRounded(r, roundness, 8, cur_color) else rl.drawRectangleRoundedLinesEx(r, roundness, 8, line_width, cur_color);
        return;
    };
    if (mode == .fill) rl.drawRectangleRec(r, cur_color) else rl.drawRectangleLinesEx(r, line_width, cur_color);
}

fn segmentsFor(r: f32) i32 {
    return std.math.clamp(@as(i32, @intFromFloat(@sqrt(@max(r, 1)) * 6)), 12, 128);
}

fn circle(mode: Mode, x: f32, y: f32, r: f32) void {
    if (!engine.canDraw()) return;
    const ctr: Vec2 = .{ .x = x, .y = y };
    if (mode == .fill) {
        rl.drawCircleSector(ctr, r, 0, 360, segmentsFor(r), cur_color);
    } else if (line_width <= 1) {
        rl.drawCircleLinesV(ctr, r, cur_color);
    } else {
        rl.drawRing(ctr, @max(0, r - line_width / 2), r + line_width / 2, 0, 360, segmentsFor(r), cur_color);
    }
}

fn ellipse(mode: Mode, x: f32, y: f32, rx: f32, ry: f32) void {
    if (!engine.canDraw()) return;
    // drawn as a scaled circle so it respects sub-pixel positions and line width
    const ix: i32 = @intFromFloat(@round(x));
    const iy: i32 = @intFromFloat(@round(y));
    if (mode == .fill) rl.drawEllipse(ix, iy, rx, ry, cur_color) else rl.drawEllipseLines(ix, iy, rx, ry, cur_color);
}

fn arc(mode: Mode, x: f32, y: f32, r: f32, a1: f32, a2: f32) void {
    if (!engine.canDraw()) return;
    const d1 = std.math.radiansToDegrees(a1);
    const d2 = std.math.radiansToDegrees(a2);
    const ctr: Vec2 = .{ .x = x, .y = y };
    if (mode == .fill) {
        rl.drawCircleSector(ctr, r, d1, d2, segmentsFor(r), cur_color);
    } else {
        rl.drawRing(ctr, @max(0, r - line_width / 2), r + line_width / 2, d1, d2, segmentsFor(r), cur_color);
    }
}

/// Collect x,y pairs from varargs starting at `first`, or from a single table.
fn collectPoints(l: *c.State, first: c_int, out: []Vec2) usize {
    const top = c.lua_gettop(l);
    var n: usize = 0;
    if (c.lua_type(l, first) == c.TTABLE) {
        const len: usize = @intCast(c.lua_rawlen(l, first));
        var i: usize = 0;
        while (i + 1 < len + 1 and n < out.len) : (i += 2) {
            _ = c.lua_rawgeti(l, first, @intCast(i + 1));
            _ = c.lua_rawgeti(l, first, @intCast(i + 2));
            out[n] = .{ .x = @floatCast(c.lua_tonumberx(l, -2, null)), .y = @floatCast(c.lua_tonumberx(l, -1, null)) };
            c.lua_pop(l, 2);
            n += 1;
        }
        return n;
    }
    var i: c_int = first;
    while (i + 1 <= top and n < out.len) : (i += 2) {
        out[n] = .{ .x = @floatCast(c.luaL_checknumber(l, i)), .y = @floatCast(c.luaL_checknumber(l, i + 1)) };
        n += 1;
    }
    return n;
}

fn line(l: *c.State) bind.Pushed {
    if (!engine.canDraw()) return .{ .n = 0 };
    var pts: [512]Vec2 = undefined;
    const n = collectPoints(l, 1, &pts);
    if (n < 2) return .{ .n = 0 };
    for (0..n - 1) |i| rl.drawLineEx(pts[i], pts[i + 1], line_width, cur_color);
    return .{ .n = 0 };
}

fn signedArea(pts: []const Vec2) f32 {
    var a: f32 = 0;
    for (pts, 0..) |p, i| {
        const q = pts[(i + 1) % pts.len];
        a += p.x * q.y - q.x * p.y;
    }
    return a / 2;
}

fn polygon(l: *c.State, mode: Mode) bind.Pushed {
    if (!engine.canDraw()) return .{ .n = 0 };
    var pts: [512]Vec2 = undefined;
    const n = collectPoints(l, 2, &pts);
    if (n < 3) return .{ .n = 0 };
    if (mode == .line) {
        for (0..n) |i| rl.drawLineEx(pts[i], pts[(i + 1) % n], line_width, cur_color);
        return .{ .n = 0 };
    }
    // raylib culls clockwise triangles in screen space (y down => positive area is clockwise)
    if (signedArea(pts[0..n]) > 0) std.mem.reverse(Vec2, pts[0..n]);
    rl.drawTriangleFan(pts[0..n], cur_color);
    return .{ .n = 0 };
}

fn triangle(mode: Mode, x1: f32, y1: f32, x2: f32, y2: f32, x3: f32, y3: f32) void {
    if (!engine.canDraw()) return;
    var p = [3]Vec2{ .{ .x = x1, .y = y1 }, .{ .x = x2, .y = y2 }, .{ .x = x3, .y = y3 } };
    if (mode == .line) {
        for (0..3) |i| rl.drawLineEx(p[i], p[(i + 1) % 3], line_width, cur_color);
        return;
    }
    if (signedArea(&p) > 0) std.mem.swap(Vec2, &p[1], &p[2]);
    rl.drawTriangle(p[0], p[1], p[2], cur_color);
}

fn point(x: f32, y: f32) void {
    if (!engine.canDraw()) return;
    rl.drawRectangleRec(.{ .x = @floor(x), .y = @floor(y), .width = 1, .height = 1 }, cur_color);
}

fn gradient(x: f32, y: f32, w: f32, h: f32, top: Color, bottom: Color, horizontal: ?bool) void {
    if (!engine.canDraw()) return;
    const r: Rect = .{ .x = x, .y = y, .width = w, .height = h };
    // corners: top-left, bottom-left, bottom-right, top-right
    if (horizontal orelse false) rl.drawRectangleGradientEx(r, top, top, bottom, bottom) else rl.drawRectangleGradientEx(r, top, bottom, bottom, top);
}

// ---------------------------------------------------------------- text
const Align = enum { left, center, right };
const PrintOpts = struct {
    font: ?*font.Font = null,
    size: ?f32 = null,
    color: ?Color = null,
    @"align": Align = .left,
    width: ?f32 = null,
    r: f32 = 0,
    outline: ?Color = null,
    outline_size: ?f32 = null,
};

const outline_dirs = [_][2]f32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 }, .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } };

fn toZ(alloc: std.mem.Allocator, lines: []const []const u8) ![]const [:0]const u8 {
    const out = try alloc.alloc([:0]const u8, lines.len);
    for (lines, 0..) |ln, i| out[i] = try util.dupeZ(alloc, ln);
    return out;
}

/// Draw wrapped lines with glyphs baked at exactly `size` px, aligned inside `box`, with an optional
/// outline `ow` px thick.
fn drawLines(rf: *font.FontObj, lines: []const [:0]const u8, x: f32, y: f32, size: f32, lh: f32, al: Align, box: f32, col: Color, outline: ?Color, ow: f32, k: f32) void {
    const spacing = font.spacingFor(rf, size);
    for (lines, 0..) |z, i| {
        // k > 1 (ui layer): rasterize at size*k; the current transform scales the quads back up
        const f = rf.fontFor(z, size * k);
        var lx = x;
        if (al != .left) {
            const w = rl.measureTextEx(f, z, size, spacing).x;
            lx = switch (al) {
                .center => x + (box - w) / 2,
                .right => x + box - w,
                .left => x,
            };
        }
        const px = @round(lx * k) / k;
        const py = @round((y + lh * @as(f32, @floatFromInt(i))) * k) / k;
        if (outline) |oc| {
            const o = @max(1, @round(ow * k)) / k;
            for (outline_dirs) |d| rl.drawTextEx(f, z, .{ .x = px + d[0] * o, .y = py + d[1] * o }, size, spacing, oc);
        }
        rl.drawTextEx(f, z, .{ .x = px, .y = py }, size, spacing, col);
    }
}

fn deferText() bool {
    return engine.conf.hires_text and main_rt != null and target_depth == 0 and !in_overlay;
}

/// Text measured from Lua matches what will be drawn: at window resolution while it is deferred
/// (or drawn in the ui layer).
fn syncTextScale() void {
    if (ui_mode) {
        font.measure_scale = if (view_sx > 0) view_sx else 1;
        return;
    }
    font.measure_scale = if (engine.conf.hires_text and main_rt != null and target_depth == 0 and !in_overlay and view_sx > 0) view_sx else 1;
}

// ---------------------------------------------------------------- ui layer
/// Between ui_begin() and ui_end() (in moon.overlay), drawing uses canvas coordinates but goes
/// straight to the window, after the canvas and its window-resolution text: menus and HUD drawn
/// there cover everything below them, and their text is sharp.
var ui_mode = false;

fn uiScale() f32 {
    return if (ui_mode) view_sx * xf.scaleFactor() else 1;
}

fn uiBegin() !void {
    if (!engine.canDraw()) return;
    if (!in_overlay) return bind.fail("gfx.ui_begin: call it from moon.overlay (after the canvas is shown)", .{});
    if (ui_mode) return;
    rl.gl.rlDrawRenderBatchActive();
    rl.gl.rlPushMatrix();
    rl.gl.rlTranslatef(view_x, view_y, 0);
    rl.gl.rlScalef(view_sx, view_sy, 1);
    xf = .{};
    ui_mode = true;
    syncTextScale();
}

fn uiEnd() void {
    if (!engine.canDraw() or !ui_mode) return;
    if (clip_active) {
        rl.endScissorMode();
        clip_active = false;
    }
    while (matrix_depth > 0) : (matrix_depth -= 1) rl.gl.rlPopMatrix();
    rl.gl.rlDrawRenderBatchActive();
    rl.gl.rlPopMatrix();
    ui_mode = false;
    xf = .{};
    syncTextScale();
}

fn deferArena() std.mem.Allocator {
    if (defer_arena_state == null) defer_arena_state = std.heap.ArenaAllocator.init(engine.gpa);
    return defer_arena_state.?.allocator();
}

fn deferPrint(rf: *font.FontObj, lines: []const []const u8, x: f32, y: f32, size: f32, lh: f32, opts: PrintOpts, col: Color) !void {
    const k = view_sx * xf.scaleFactor();
    const pos = xf.apply(x, y);
    try deferred.append(engine.gpa, .{
        .rf = rf,
        .lines = try toZ(deferArena(), lines),
        .x = pos[0],
        .y = pos[1],
        .size = size * k,
        .lh = lh * k,
        .box = (opts.width orelse 0) * k,
        .ow = (opts.outline_size orelse 0.5) * k,
        .al = opts.@"align",
        .r = xf.angle() + opts.r,
        .col = col,
        .outline = opts.outline,
        .clip = if (clip_active) clip_rect else null,
    });
}

/// Draw the queued text with the canvas placed at (ox, oy) in the current target.
fn flushDeferredText(ox: f32, oy: f32) void {
    if (deferred.items.len == 0) return;
    const saved = font.measure_scale;
    font.measure_scale = 1;
    defer font.measure_scale = saved;
    var clip_on = false;
    for (deferred.items) |e| {
        if (e.clip) |cr| {
            rl.beginScissorMode(@intFromFloat(@floor(ox + cr[0] * view_sx)), @intFromFloat(@floor(oy + cr[1] * view_sy)), @intFromFloat(@ceil(cr[2] * view_sx)), @intFromFloat(@ceil(cr[3] * view_sy)));
            clip_on = true;
        } else if (clip_on) {
            rl.endScissorMode();
            clip_on = false;
        }
        const wx = ox + e.x * view_sx;
        const wy = oy + e.y * view_sy;
        if (@abs(e.r) > 0.0001) {
            rl.gl.rlPushMatrix();
            rl.gl.rlTranslatef(wx, wy, 0);
            rl.gl.rlRotatef(std.math.radiansToDegrees(e.r), 0, 0, 1);
            drawLines(e.rf, e.lines, 0, 0, e.size, e.lh, e.al, e.box, e.col, e.outline, e.ow, 1);
            rl.gl.rlPopMatrix();
        } else {
            drawLines(e.rf, e.lines, wx, wy, e.size, e.lh, e.al, e.box, e.col, e.outline, e.ow, 1);
        }
    }
    if (clip_on) rl.endScissorMode();
}

fn clearDeferredText() void {
    deferred.clearRetainingCapacity();
    if (defer_arena_state) |*a| _ = a.reset(.retain_capacity);
}

fn print(l: *c.State, text_any: bind.Any, x: f32, y: f32, opts_in: ?PrintOpts) !f32 {
    const opts = opts_in orelse PrintOpts{};
    var len: usize = 0;
    const p = c.luaL_tolstring(l, text_any.idx, &len); // accepts numbers, booleans, etc.
    const text = p[0..len];
    const fo = if (opts.font) |f| f.obj else currentFont();
    const size = opts.size orelse @as(f32, @floatFromInt(fo.base_size));
    const col = opts.color orelse cur_color;
    const rf = font.resolve(fo, text);
    const lh = size * rf.line_height;

    var arena_state = std.heap.ArenaAllocator.init(engine.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const lines = try font.wrap(arena, fo, text, size, opts.width orelse 0);
    defer c.lua_pop(l, 1);
    if (!engine.canDraw()) return lh * @as(f32, @floatFromInt(lines.len));
    if (deferText()) {
        try deferPrint(rf, lines, x, y, size, lh, opts, col);
        return lh * @as(f32, @floatFromInt(lines.len));
    }

    if (opts.r != 0) {
        rl.gl.rlPushMatrix();
        rl.gl.rlTranslatef(x, y, 0);
        rl.gl.rlRotatef(std.math.radiansToDegrees(opts.r), 0, 0, 1);
    }
    const bx: f32 = if (opts.r != 0) 0 else x;
    const by: f32 = if (opts.r != 0) 0 else y;
    drawLines(rf, try toZ(arena, lines), bx, by, size, lh, opts.@"align", opts.width orelse 0, col, opts.outline, opts.outline_size orelse 1, uiScale());
    if (opts.r != 0) rl.gl.rlPopMatrix();
    return lh * @as(f32, @floatFromInt(lines.len));
}

fn textSize(l: *c.State, text: [:0]const u8, f: ?*font.Font, size: ?f32) struct { f32, f32 } {
    _ = l;
    const fo = if (f) |ff| ff.obj else currentFont();
    const v = font.measure(fo, text, size orelse @as(f32, @floatFromInt(fo.base_size)));
    return .{ v.x, v.y };
}

fn wrapText(l: *c.State, text: []const u8, w: f32, f: ?*font.Font, size: ?f32) !bind.Pushed {
    const fo = if (f) |ff| ff.obj else currentFont();
    const lines = try font.wrap(engine.gpa, fo, text, size orelse @as(f32, @floatFromInt(fo.base_size)), w);
    defer engine.gpa.free(lines);
    c.lua_createtable(l, @intCast(lines.len), 0);
    for (lines, 0..) |ln, i| {
        bind.pushStr(l, ln);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- screen
fn vWidth() i32 {
    return virtualW();
}
fn vHeight() i32 {
    return virtualH();
}
fn dimensions() struct { i32, i32 } {
    return .{ virtualW(), virtualH() };
}

fn setPost(l: *c.State, rest: bind.Rest) void {
    post_chain.clearRetainingCapacity();
    var i: c_int = 0;
    while (i < rest.count) : (i += 1) {
        const s = bind.checkUser(l, Shader, rest.first + i);
        post_chain.append(engine.gpa, s.idx) catch {};
    }
}

fn setClearColor(col: Color, letterbox: ?Color) void {
    clear_color = col;
    if (letterbox) |lb| letterbox_color = lb;
}

pub var screenshot_request: ?[]u8 = null;
var screenshot_to_save_dir = true;

fn screenshot(p: []const u8) bool {
    if (!engine.canDraw()) return false;
    if (screenshot_request) |old| engine.gpa.free(old);
    screenshot_request = engine.gpa.dupe(u8, p) catch return false;
    screenshot_to_save_dir = true;
    return true;
}

/// Capture the next presented frame into a file path relative to the working directory (CLI).
pub fn requestScreenshotFile(p: []const u8) void {
    if (screenshot_request) |old| engine.gpa.free(old);
    screenshot_request = engine.gpa.dupe(u8, p) catch return;
    screenshot_to_save_dir = false;
}

fn view() struct { f32, f32, f32, f32 } {
    return .{ view_x, view_y, view_sx, view_sy };
}

fn toVirtual(sx: f32, sy: f32) struct { f32, f32 } {
    return .{ (sx - view_x) / view_sx, (sy - view_y) / view_sy };
}

fn saveTexturePng(slot: u32, p: []const u8, to_save_dir: bool) bool {
    if (!engine.canDraw()) return false;
    const t = tex(slot);
    var img = rl.loadImageFromTexture(t.tex) catch return false;
    defer rl.unloadImage(img);
    if (t.rt != null) rl.imageFlipVertical(&img);
    return exportPng(img, p, to_save_dir);
}

fn exportPng(img: rl.Image, p: []const u8, to_save_dir: bool) bool {
    var buf: [1024]u8 = undefined;
    const full = if (to_save_dir) blk: {
        const root = engine.vfs.save_root orelse return false;
        break :blk util.bufPrintZ(&buf, "{s}/{s}", .{ root, p }) catch return false;
    } else util.bufPrintZ(&buf, "{s}", .{p}) catch return false;
    const ok = rl.exportImage(img, full);
    if (ok) log.info("screenshot saved to {s}", .{full});
    return ok;
}

// ================================================================ frame lifecycle (called by app.zig)
fn ensureMainCanvas() void {
    if (engine.conf.scale_mode == .none) return;
    const w = engine.conf.width;
    const h = engine.conf.height;
    if (main_rt) |rt| if (rt.texture.width == w and rt.texture.height == h) return;
    if (main_rt) |rt| rl.unloadRenderTexture(rt);
    main_rt = rl.loadRenderTexture(w, h) catch null;
    if (main_rt) |rt| applyFilter(rt.texture, engine.conf.filter);
}

fn ensurePostTargets() void {
    const w = virtualW();
    const h = virtualH();
    for (&post_rt) |*p| {
        if (p.*) |rt| if (rt.texture.width == w and rt.texture.height == h) continue;
        if (p.*) |rt| rl.unloadRenderTexture(rt);
        p.* = rl.loadRenderTexture(w, h) catch null;
        if (p.*) |rt| applyFilter(rt.texture, engine.conf.filter);
    }
}

fn computeView() void {
    const sw: f32 = @floatFromInt(rl.getScreenWidth());
    const sh: f32 = @floatFromInt(rl.getScreenHeight());
    const vw: f32 = @floatFromInt(engine.conf.width);
    const vh: f32 = @floatFromInt(engine.conf.height);
    switch (engine.conf.scale_mode) {
        .none => {
            view_sx = 1;
            view_sy = 1;
            view_x = 0;
            view_y = 0;
            return;
        },
        .pixel => {
            const s = @max(1, @floor(@min(sw / vw, sh / vh)));
            const s_fit = @min(sw / vw, sh / vh);
            // fall back to fractional scaling when the window is smaller than the game
            const sc = if (s_fit < 1) s_fit else s;
            view_sx = sc;
            view_sy = sc;
        },
        .fit => {
            const s = @min(sw / vw, sh / vh);
            view_sx = s;
            view_sy = s;
        },
        .stretch => {
            view_sx = sw / vw;
            view_sy = sh / vh;
        },
    }
    view_x = @floor((sw - vw * view_sx) / 2);
    view_y = @floor((sh - vh * view_sy) / 2);
}

fn resetState() void {
    cur_color = rl.Color.white;
    line_width = 1;
    current_shader = null;
    cur_blend = .alpha;
    target_depth = 0;
    matrix_depth = 0;
    clip_active = false;
    xf = .{};
}

pub fn beginFrame() void {
    last_sprites = stat_sprites;
    last_switches = stat_switches;
    stat_sprites = 0;
    stat_switches = 0;
    stat_last_tex = 0;
    resetState();
    clearDeferredText();
    if (!engine.canDraw()) return;
    computeView();
    ensureMainCanvas();
    in_overlay = false;
    syncTextScale();
    if (main_rt) |rt| rl.beginTextureMode(rt);
    rl.clearBackground(clear_color);
}

/// Finish the game's drawing: unwind state and present the main canvas to the window.
pub fn endFrame() void {
    if (!engine.canDraw()) return;
    if (clip_active) rl.endScissorMode();
    clip_active = false;
    while (matrix_depth > 0) : (matrix_depth -= 1) rl.gl.rlPopMatrix();
    rl.endShaderMode();
    rl.endBlendMode();
    rl.endTextureMode();
    target_depth = 0;

    rl.clearBackground(letterbox_color);
    const rt = main_rt orelse {
        in_overlay = true;
        syncTextScale();
        return;
    };
    var src_tex = rt.texture;
    const vw: f32 = @floatFromInt(rt.texture.width);
    const vh: f32 = @floatFromInt(rt.texture.height);
    const n = post_chain.items.len;
    if (n > 0) {
        ensurePostTargets();
        // all passes but the last render into ping-pong targets
        var i: usize = 0;
        while (i + 1 < n) : (i += 1) {
            const dst = post_rt[i % 2] orelse break;
            rl.beginTextureMode(dst);
            rl.clearBackground(rl.Color.blank);
            bindShaderForPost(post_chain.items[i], vw, vh);
            blitCanvas(src_tex, vw, vh, 0, 0, vw, vh);
            rl.endShaderMode();
            rl.endTextureMode();
            src_tex = dst.texture;
        }
    }
    const last: ?u32 = if (n > 0) post_chain.items[n - 1] else null;
    presentCanvas(src_tex, last, vw, vh, view_x, view_y);
    flushDeferredText(view_x, view_y);
    in_overlay = true;
    resetState();
    syncTextScale();
}

fn presentCanvas(src: rl.Texture2D, last: ?u32, vw: f32, vh: f32, ox: f32, oy: f32) void {
    if (last) |idx| bindShaderForPost(idx, vw, vh);
    blitCanvas(src, vw, vh, ox, oy, vw * view_sx, vh * view_sy);
    if (last != null) rl.endShaderMode();
}

/// Copy the canvas (or a post pass) without blending. The canvas alpha channel is only blending
/// bookkeeping: wherever something translucent was drawn it drops below 1, and blending it again here
/// would darken those areas against the clear color (a 55% black banner came out almost black).
fn blitCanvas(src: rl.Texture2D, vw: f32, vh: f32, dx: f32, dy: f32, dw: f32, dh: f32) void {
    rl.gl.rlDrawRenderBatchActive();
    rl.gl.rlDisableColorBlend();
    rl.drawTexturePro(src, .{ .x = 0, .y = 0, .width = vw, .height = -vh }, .{ .x = dx, .y = dy, .width = dw, .height = dh }, .{ .x = 0, .y = 0 }, 0, rl.Color.white);
    rl.gl.rlDrawRenderBatchActive();
    rl.gl.rlEnableColorBlend();
}

fn bindShaderForPost(idx: u32, vw: f32, vh: f32) void {
    const e = shaders.items[idx];
    if (e.loc_time >= 0) {
        const t: f32 = @floatCast(engine.time);
        rl.setShaderValue(e.sh, e.loc_time, &t, .float);
    }
    if (e.loc_res >= 0) {
        const res = [2]f32{ vw, vh };
        rl.setShaderValue(e.sh, e.loc_res, &res, .vec2);
    }
    rl.beginShaderMode(e.sh);
}

/// Save the finished frame (canvas, window-resolution text, ui layer and overlays) as shown in the
/// window, cropped to the game area.
fn takeScreenshotIfRequested() void {
    const p = screenshot_request orelse return;
    defer {
        engine.gpa.free(p);
        screenshot_request = null;
    }
    rl.gl.rlDrawRenderBatchActive();
    var img = rl.loadImageFromScreen() catch return;
    defer rl.unloadImage(img);
    if (main_rt) |rt| {
        const w: f32 = @floatFromInt(rt.texture.width);
        const h: f32 = @floatFromInt(rt.texture.height);
        const crop: rl.Rectangle = .{ .x = view_x, .y = view_y, .width = @round(w * view_sx), .height = @round(h * view_sy) };
        if (crop.width > 0 and crop.height > 0 and crop.x + crop.width <= @as(f32, @floatFromInt(img.width)) + 0.5 and crop.y + crop.height <= @as(f32, @floatFromInt(img.height)) + 0.5) {
            rl.imageCrop(&img, crop);
        }
    }
    // frames are opaque: drop the alpha channel (see blitCanvas)
    rl.imageFormat(&img, .uncompressed_r8g8b8);
    _ = exportPng(img, p, screenshot_to_save_dir);
}

/// Overlay drawing happens in window coordinates after presentation.
pub fn endOverlay() void {
    if (!engine.canDraw()) return;
    uiEnd();
    takeScreenshotIfRequested();
    if (clip_active) rl.endScissorMode();
    clip_active = false;
    while (matrix_depth > 0) : (matrix_depth -= 1) rl.gl.rlPopMatrix();
    rl.endShaderMode();
    rl.endBlendMode();
    in_overlay = false;
    xf = .{};
    syncTextScale();
}

pub fn shutdown() void {
    if (engine.canDraw()) {
        if (main_rt) |rt| rl.unloadRenderTexture(rt);
        for (post_rt) |p| if (p) |rt| rl.unloadRenderTexture(rt);
    }
    main_rt = null;
    post_rt = .{ null, null };
    deferred.clearAndFree(engine.gpa);
    if (defer_arena_state) |*a| a.deinit();
    defer_arena_state = null;
    for (0..slot_count) |s| {
        const t = tex(@intCast(s));
        if (t.alive) t.release();
    }
    for (shaders.items) |*s| if (s.refs > 0 and engine.canDraw() and s.sh.id != 0) rl.unloadShader(s.sh);
    for (&blocks) |*b| if (b.*) |blk| {
        engine.gpa.destroy(blk);
        b.* = null;
    };
    slot_count = 0;
    free_slots.clearAndFree(engine.gpa);
    by_path.clearAndFree(engine.gpa);
    shaders.clearAndFree(engine.gpa);
    shader_free.clearAndFree(engine.gpa);
    post_chain.clearAndFree(engine.gpa);
    cur_font = null;
    cur_font_ref = .{};
    if (screenshot_request) |p| engine.gpa.free(p);
    screenshot_request = null;
}

pub fn luaOpen(l: *c.State) void {
    bind.registerType(l, Image);
    bind.registerType(l, Canvas);
    bind.registerType(l, Shader);
    bind.registerType(l, Batch);
    bind.registerType(l, font.Font);
}

pub fn luaClose(l: *c.State) void {
    if (cur_font_vm != l) return;
    cur_font_ref.release(l);
    cur_font = null;
    cur_font_vm = null;
}
