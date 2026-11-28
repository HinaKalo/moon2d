//! moon.terrain — an editable tile grid for large maps (ground types, walls, water), drawn in chunks
//! with automatic edge transitions.
//!
//! A terrain has one or more layers of u16 cells (0-based cell coordinates, row-major). Layer 1 is
//! drawn: every value can be given a tile type with base frames (a variant is picked per cell from a
//! hash of its position) and transition overlays. Where a neighbour has a type of higher
//! `priority`, that type's `edges` frame for the 4-bit mask of matching orthogonal neighbours
//! (N=1, E=2, S=4, W=8) is drawn over the cell, then its `corners` frame for matching diagonal
//! neighbours (NE=1, SE=2, SW=4, NW=8) not already covered by an edge. Each chunk keeps its list of
//! quads and rebuilds it only when one of its cells (or a neighbouring cell) changes.
//!
//! A layer can drive a moon.physics tile grid (collide) and a moon.path grid (pathing); both are
//! updated natively on every set. save/load/hash use an explicit little-endian encoding.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const gfx = @import("gfx.zig");
const physics = @import("physics.zig");
const path = @import("path.zig");

pub const lua_name = "terrain";
pub const lua_types = .{Terrain};

const max_types = 1024;
const max_layers = 8;
const save_magic = "MTRN";
const save_version: u32 = 1;

const Rect = rl.Rectangle;

pub const TileType = struct {
    defined: bool = false,
    slot: ?u32 = null,
    base: std.ArrayList(Rect) = .empty,
    edges: [16]?Rect = @splat(null),
    corners: [16]?Rect = @splat(null),
    priority: i32 = 0,
    color: rl.Color = rl.Color.white,

    fn deinit(self: *TileType) void {
        self.base.deinit(engine.gpa);
        if (self.slot) |s| gfx.releaseTexture(s);
        self.* = .{};
    }
};

const Quad = struct { slot: u32, src: Rect, x: f32, y: f32, col: rl.Color };

const ChunkCache = struct {
    dirty: bool = true,
    quads: std.ArrayList(Quad) = .empty,
};

pub const TerrainData = struct {
    cols: i32,
    rows: i32,
    tile: f32,
    ox: f32 = 0,
    oy: f32 = 0,
    chunk: i32 = 16,
    ccols: i32 = 0,
    crows: i32 = 0,
    layers: [][]u16 = &.{},
    types: std.ArrayList(TileType) = .empty,
    chunks: []ChunkCache = &.{},
    phys: ?*physics.WorldData = null,
    phys_layer: usize = 0,
    grid: ?*path.GridData = null,
    grid_layer: usize = 0,
    grid_costs: std.AutoHashMapUnmanaged(u16, f32) = .empty,
    grid_default: f32 = 1,
    drawn: usize = 0,

    pub fn init(cols: i32, rows: i32, tile: f32, chunk: i32, nlayers: usize) !*TerrainData {
        const d = try engine.gpa.create(TerrainData);
        errdefer engine.gpa.destroy(d);
        d.* = .{ .cols = cols, .rows = rows, .tile = tile, .chunk = chunk };
        d.ccols = @divFloor(cols + chunk - 1, chunk);
        d.crows = @divFloor(rows + chunk - 1, chunk);
        d.layers = try engine.gpa.alloc([]u16, nlayers);
        const n: usize = @intCast(cols * rows);
        for (d.layers) |*layer| {
            layer.* = try engine.gpa.alloc(u16, n);
            @memset(layer.*, 0);
        }
        d.chunks = try engine.gpa.alloc(ChunkCache, @intCast(d.ccols * d.crows));
        for (d.chunks) |*ch| ch.* = .{};
        return d;
    }

    pub fn deinit(self: *TerrainData) void {
        for (self.layers) |layer| engine.gpa.free(layer);
        engine.gpa.free(self.layers);
        for (self.types.items) |*t| t.deinit();
        self.types.deinit(engine.gpa);
        for (self.chunks) |*ch| ch.quads.deinit(engine.gpa);
        engine.gpa.free(self.chunks);
        self.grid_costs.deinit(engine.gpa);
    }

    pub fn inBounds(self: *const TerrainData, cx: i32, cy: i32) bool {
        return cx >= 0 and cy >= 0 and cx < self.cols and cy < self.rows;
    }

    pub fn index(self: *const TerrainData, cx: i32, cy: i32) usize {
        return @intCast(cy * self.cols + cx);
    }

    pub fn get(self: *const TerrainData, layer: usize, cx: i32, cy: i32) u16 {
        if (!self.inBounds(cx, cy)) return 0;
        return self.layers[layer][self.index(cx, cy)];
    }

    fn markDirty(self: *TerrainData, cx: i32, cy: i32) void {
        // the cell's chunk and any chunk whose cells border it (overlays read neighbours)
        var dy: i32 = -1;
        while (dy <= 1) : (dy += 1) {
            var dx: i32 = -1;
            while (dx <= 1) : (dx += 1) {
                const x = cx + dx;
                const y = cy + dy;
                if (!self.inBounds(x, y)) continue;
                const k: usize = @intCast(@divFloor(y, self.chunk) * self.ccols + @divFloor(x, self.chunk));
                self.chunks[k].dirty = true;
            }
        }
    }

    pub fn markAllDirty(self: *TerrainData) void {
        for (self.chunks) |*ch| ch.dirty = true;
    }

    fn gridCost(self: *const TerrainData, v: u16) f32 {
        return self.grid_costs.get(v) orelse self.grid_default;
    }

    pub fn set(self: *TerrainData, layer: usize, cx: i32, cy: i32, v: u16) void {
        if (!self.inBounds(cx, cy)) return;
        const i = self.index(cx, cy);
        if (self.layers[layer][i] == v) return;
        self.layers[layer][i] = v;
        if (layer == 0) self.markDirty(cx, cy);
        if (self.phys) |ph| if (self.phys_layer == layer) ph.setCell(cx, cy, v);
        if (self.grid) |g| if (self.grid_layer == layer) {
            if (g.inBounds(cx, cy)) g.cost[g.index(cx, cy)] = self.gridCost(v);
        };
    }

    pub fn typeOf(self: *const TerrainData, v: u16) ?*const TileType {
        if (v >= self.types.items.len) return null;
        const t = &self.types.items[v];
        return if (t.defined) t else null;
    }

    fn variantHash(x: i32, y: i32) u32 {
        var h: u32 = @bitCast(x *% 73856093 ^ y *% 19349663);
        h ^= h >> 13;
        h *%= 0x5bd1e995;
        h ^= h >> 15;
        return h;
    }

    fn pushQuad(self: *TerrainData, ch: *ChunkCache, t: *const TileType, src: Rect, cx: i32, cy: i32) !void {
        _ = self;
        const slot = t.slot orelse return;
        try ch.quads.append(engine.gpa, .{ .slot = slot, .src = src, .x = @floatFromInt(cx), .y = @floatFromInt(cy), .col = t.color });
    }

    fn rebuild(self: *TerrainData, k: usize) !void {
        const ch = &self.chunks[k];
        ch.quads.clearRetainingCapacity();
        ch.dirty = false;
        const kx: i32 = @intCast(@as(i32, @intCast(k)) - @divFloor(@as(i32, @intCast(k)), self.ccols) * self.ccols);
        const ky: i32 = @divFloor(@as(i32, @intCast(k)), self.ccols);
        const x0 = kx * self.chunk;
        const y0 = ky * self.chunk;
        var cy = y0;
        while (cy < @min(y0 + self.chunk, self.rows)) : (cy += 1) {
            var cx = x0;
            while (cx < @min(x0 + self.chunk, self.cols)) : (cx += 1) {
                const v = self.get(0, cx, cy);
                const own = self.typeOf(v);
                const own_pri: i32 = if (own) |t| t.priority else std.math.minInt(i32);
                if (own) |t| if (t.base.items.len > 0) {
                    const vi = variantHash(cx, cy) % @as(u32, @intCast(t.base.items.len));
                    try self.pushQuad(ch, t, t.base.items[vi], cx, cy);
                };
                // overlays from higher-priority neighbours, lowest priority first
                const offs = [8][2]i32{ .{ 0, -1 }, .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 } };
                var nv: [8]u16 = undefined;
                for (offs, 0..) |o, i| nv[i] = self.get(0, cx + o[0], cy + o[1]);
                var cand: [8]u16 = undefined;
                var nc: usize = 0;
                for (nv) |u| {
                    if (u == v) continue;
                    const ut = self.typeOf(u) orelse continue;
                    if (ut.priority <= own_pri) continue;
                    var dup = false;
                    for (cand[0..nc]) |e| if (e == u) {
                        dup = true;
                        break;
                    };
                    if (!dup) {
                        cand[nc] = u;
                        nc += 1;
                    }
                }
                // sort candidates by (priority, value)
                var i: usize = 1;
                while (i < nc) : (i += 1) {
                    var j = i;
                    while (j > 0) {
                        const a = self.typeOf(cand[j - 1]).?;
                        const b = self.typeOf(cand[j]).?;
                        if (a.priority < b.priority or (a.priority == b.priority and cand[j - 1] < cand[j])) break;
                        std.mem.swap(u16, &cand[j - 1], &cand[j]);
                        j -= 1;
                    }
                }
                for (cand[0..nc]) |u| {
                    const ut = self.typeOf(u).?;
                    var mask: usize = 0;
                    if (nv[0] == u) mask |= 1;
                    if (nv[1] == u) mask |= 2;
                    if (nv[2] == u) mask |= 4;
                    if (nv[3] == u) mask |= 8;
                    if (mask != 0) if (ut.edges[mask]) |src| try self.pushQuad(ch, ut, src, cx, cy);
                    var dmask: usize = 0;
                    if (nv[4] == u and nv[0] != u and nv[1] != u) dmask |= 1; // NE
                    if (nv[5] == u and nv[1] != u and nv[2] != u) dmask |= 2; // SE
                    if (nv[6] == u and nv[2] != u and nv[3] != u) dmask |= 4; // SW
                    if (nv[7] == u and nv[3] != u and nv[0] != u) dmask |= 8; // NW
                    if (dmask != 0) if (ut.corners[dmask]) |src| try self.pushQuad(ch, ut, src, cx, cy);
                }
            }
        }
    }

    /// Draw the chunks overlapping a world rectangle; returns the number of quads.
    pub fn draw(self: *TerrainData, x: f32, y: f32, w: f32, h: f32) !usize {
        const span = self.tile * @as(f32, @floatFromInt(self.chunk));
        const k0x: i32 = @max(0, @as(i32, @intFromFloat(@floor((x - self.ox) / span))));
        const k0y: i32 = @max(0, @as(i32, @intFromFloat(@floor((y - self.oy) / span))));
        const k1x: i32 = @min(self.ccols - 1, @as(i32, @intFromFloat(@floor((x + w - self.ox) / span))));
        const k1y: i32 = @min(self.crows - 1, @as(i32, @intFromFloat(@floor((y + h - self.oy) / span))));
        var n: usize = 0;
        const can = engine.canDraw();
        var ky = k0y;
        while (ky <= k1y) : (ky += 1) {
            var kx = k0x;
            while (kx <= k1x) : (kx += 1) {
                const k: usize = @intCast(ky * self.ccols + kx);
                if (self.chunks[k].dirty) try self.rebuild(k);
                const quads = self.chunks[k].quads.items;
                n += quads.len;
                if (!can) continue;
                for (quads) |q| {
                    const t = gfx.tex(q.slot);
                    const sx = self.tile / q.src.width;
                    const sy = self.tile / q.src.height;
                    gfx.drawTex(t, q.src, self.ox + q.x * self.tile, self.oy + q.y * self.tile, 0, sx, sy, 0, 0, q.col);
                }
            }
        }
        self.drawn = n;
        return n;
    }

    pub fn encode(self: *const TerrainData, out: *std.ArrayList(u8)) !void {
        out.clearRetainingCapacity();
        try out.appendSlice(engine.gpa, save_magic);
        var b4: [4]u8 = undefined;
        inline for (.{ save_version, @as(u32, @intCast(self.cols)), @as(u32, @intCast(self.rows)), @as(u32, @intCast(self.layers.len)) }) |v| {
            std.mem.writeInt(u32, &b4, v, .little);
            try out.appendSlice(engine.gpa, &b4);
        }
        var b2: [2]u8 = undefined;
        for (self.layers) |layer| {
            for (layer) |v| {
                std.mem.writeInt(u16, &b2, v, .little);
                try out.appendSlice(engine.gpa, &b2);
            }
        }
    }

    pub fn decode(self: *TerrainData, bytes: []const u8) !void {
        if (bytes.len < 20 or !std.mem.eql(u8, bytes[0..4], save_magic)) return error.BadMagic;
        const ver = std.mem.readInt(u32, bytes[4..8], .little);
        const cols = std.mem.readInt(u32, bytes[8..12], .little);
        const rows = std.mem.readInt(u32, bytes[12..16], .little);
        const nl = std.mem.readInt(u32, bytes[16..20], .little);
        if (ver != save_version) return error.BadVersion;
        if (cols != self.cols or rows != self.rows or nl != self.layers.len) return error.SizeMismatch;
        const n: usize = @intCast(self.cols * self.rows);
        if (bytes.len != 20 + n * nl * 2) return error.Truncated;
        var pos: usize = 20;
        for (self.layers, 0..) |layer, li| {
            for (layer, 0..) |*v, i| {
                const nv = std.mem.readInt(u16, bytes[pos..][0..2], .little);
                pos += 2;
                if (v.* != nv) {
                    v.* = nv;
                    const cx: i32 = @intCast(i % @as(usize, @intCast(self.cols)));
                    const cy: i32 = @intCast(i / @as(usize, @intCast(self.cols)));
                    if (self.phys) |ph| if (self.phys_layer == li) ph.setCell(cx, cy, nv);
                    if (self.grid) |g| if (self.grid_layer == li) {
                        if (g.inBounds(cx, cy)) g.cost[g.index(cx, cy)] = self.gridCost(nv);
                    };
                }
            }
        }
        self.markAllDirty();
    }
};

// ================================================================ Lua type
pub const Terrain = struct {
    pub const lua_meta = "moon.Terrain";
    data: *TerrainData,

    pub const lua_methods = .{
        .type = defineType,
        .get = get,
        .set = set,
        .fill = fill,
        .load = load,
        .cells = cells,
        .at = at,
        .cell_at = cellAt,
        .size = size,
        .tile_size = tileSize,
        .pixel_size = pixelSize,
        .collide = collide,
        .pathing = pathing,
        .draw = draw,
        .drawn = drawnCount,
        .count = count,
        .rgba = rgba,
        .save = save,
        .restore = restore,
        .hash = hashLua,
    };
    pub const lua_docs = .{
        .type = .{ "value: integer, def: {image: moon.Image, base?: {x: number, y: number, w?: number, h?: number}[], edges?: {x: number, y: number}|{x: number, y: number, w?: number, h?: number}[], corners?: {x: number, y: number}|{x: number, y: number, w?: number, h?: number}[], priority?: integer, color?: color, frame?: integer}", "", "Give a cell value a look. base: variants (picked per cell). edges/corners: 16 frames indexed by mask (list of 16, entry 1 = mask 0 unused), or {x, y} = a 4x4 grid of `frame`-sized tiles at that origin (row-major by mask). `frame` = source tile size (default: the terrain tile size). Higher priority types draw over lower ones." },
        .get = .{ "cx: integer, cy: integer, layer?: integer", "integer", "Cell value (0 outside)." },
        .set = .{ "cx: integer, cy: integer, value: integer, layer?: integer", "", "Change a cell (collision, pathing and drawing follow)." },
        .fill = .{ "cx: integer, cy: integer, w: integer, h: integer, value: integer, layer?: integer", "", "Set a rectangle of cells." },
        .load = .{ "cells: integer[], layer?: integer", "", "Set every cell of a layer from a row-major list (cols*rows values)." },
        .cells = .{ "layer?: integer", "integer[]", "Every cell of a layer, row-major." },
        .at = .{ "x: number, y: number, layer?: integer", "integer, integer, integer", "Cell value at a world position, and its cell coordinates." },
        .cell_at = .{ "x: number, y: number", "integer, integer", "Cell coordinates of a world position." },
        .size = .{ "", "integer, integer", "Columns and rows." },
        .tile_size = .{ "", "number", "Cell size in pixels." },
        .pixel_size = .{ "", "number, number", "Width and height in pixels." },
        .collide = .{ "world: moon.World, opts?: {solid?: integer[], oneway?: integer[], layer?: integer, physics_layer?: integer}", "", "Drive the physics world's tile grid from a layer (solid values; default: every non-zero value)." },
        .pathing = .{ "grid: moon.Grid, opts?: {costs?: table<integer, number>, default?: number, layer?: integer}", "", "Drive a path grid of the same size: cost per cell value (0 = wall; values not listed cost `default`, 1)." },
        .draw = .{ "x: number, y: number, w: number, h: number", "integer", "Draw layer 1 where it overlaps the rectangle (the camera view); returns the number of tiles drawn." },
        .drawn = .{ "", "integer", "Tiles drawn by the last draw." },
        .count = .{ "value: integer, layer?: integer", "integer", "How many cells have this value." },
        .rgba = .{ "palette: table<integer, color>, layer?: integer", "string", "One RGBA pixel per cell (cols*rows*4 bytes) from a value -> color table (missing: transparent): a minimap via gfx.new_image." },
        .save = .{ "", "string", "Every layer as compact bytes." },
        .restore = .{ "bytes: string", "", "Load bytes from save (same size and layer count)." },
        .hash = .{ "", "integer", "Stable hash of every layer." },
    };

    fn layerIdx(self: *Terrain, layer: ?i64) !usize {
        const li = layer orelse 1;
        if (li < 1 or li > self.data.layers.len) return bind.fail("layer {d} does not exist (1..{d})", .{ li, self.data.layers.len });
        return @intCast(li - 1);
    }

    fn readRect(l: *c.State, idx: c_int, tile: f32) Rect {
        return .{
            .x = @floatCast(bind.fieldNum(l, idx, "x", 0)),
            .y = @floatCast(bind.fieldNum(l, idx, "y", 0)),
            .width = @floatCast(bind.fieldNum(l, idx, "w", tile)),
            .height = @floatCast(bind.fieldNum(l, idx, "h", tile)),
        };
    }

    /// edges/corners: a list of 16 rects, or {x, y} = 4x4 grid origin
    fn readMasks(l: *c.State, t: c_int, name: [:0]const u8, frame: f32, out: *[16]?Rect) void {
        out.* = @splat(null);
        _ = c.lua_getfield(l, t, name.ptr);
        defer c.lua_pop(l, 1);
        if (c.lua_type(l, -1) != c.TTABLE) return;
        const m = c.lua_gettop(l);
        if (c.lua_rawlen(l, m) == 0) {
            const gx: f32 = @floatCast(bind.fieldNum(l, m, "x", 0));
            const gy: f32 = @floatCast(bind.fieldNum(l, m, "y", 0));
            for (1..16) |i| {
                const col: f32 = @floatFromInt(i % 4);
                const row: f32 = @floatFromInt(i / 4);
                out[i] = .{ .x = gx + col * frame, .y = gy + row * frame, .width = frame, .height = frame };
            }
            return;
        }
        for (1..16) |i| {
            _ = c.lua_rawgeti(l, m, @intCast(i + 1));
            if (c.lua_type(l, -1) == c.TTABLE) out[i] = readRect(l, c.lua_gettop(l), frame);
            c.lua_pop(l, 1);
        }
    }

    fn defineType(l: *c.State, self: *Terrain, value: i64, def: bind.Table) !void {
        if (value < 0 or value >= max_types) return bind.fail("terrain value must be 0..{d}", .{max_types - 1});
        const d = self.data;
        const vi: usize = @intCast(value);
        while (d.types.items.len <= vi) try d.types.append(engine.gpa, .{});
        var t = &d.types.items[vi];
        t.deinit();
        const idx = def.idx;
        _ = c.lua_getfield(l, idx, "image");
        if (bind.testUser(l, gfx.Image, -1)) |img| {
            gfx.retainTexture(img.slot);
            t.slot = img.slot;
        }
        c.lua_pop(l, 1);
        const frame: f32 = @floatCast(bind.fieldNum(l, idx, "frame", d.tile));
        t.priority = @intFromFloat(std.math.clamp(@floor(bind.fieldNum(l, idx, "priority", 0)), -1e6, 1e6));
        _ = c.lua_getfield(l, idx, "color");
        t.color = if (c.lua_type(l, -1) == c.TNIL) rl.Color.white else (bind.toColor(l, -1) orelse rl.Color.white);
        c.lua_pop(l, 1);
        _ = c.lua_getfield(l, idx, "base");
        if (c.lua_type(l, -1) == c.TTABLE) {
            const b = c.lua_gettop(l);
            const n = c.lua_rawlen(l, b);
            var i: c.Integer = 1;
            while (i <= n) : (i += 1) {
                _ = c.lua_rawgeti(l, b, i);
                if (c.lua_type(l, -1) == c.TTABLE) try t.base.append(engine.gpa, readRect(l, c.lua_gettop(l), frame));
                c.lua_pop(l, 1);
            }
        }
        c.lua_pop(l, 1);
        readMasks(l, idx, "edges", frame, &t.edges);
        readMasks(l, idx, "corners", frame, &t.corners);
        t.defined = true;
        d.markAllDirty();
    }

    fn get(self: *Terrain, cx: i32, cy: i32, layer: ?i64) !u16 {
        return self.data.get(try self.layerIdx(layer), cx, cy);
    }
    fn set(self: *Terrain, cx: i32, cy: i32, v: u16, layer: ?i64) !void {
        self.data.set(try self.layerIdx(layer), cx, cy, v);
    }
    fn fill(self: *Terrain, cx: i32, cy: i32, w: i32, h: i32, v: u16, layer: ?i64) !void {
        const li = try self.layerIdx(layer);
        var y = cy;
        while (y < cy + h) : (y += 1) {
            var x = cx;
            while (x < cx + w) : (x += 1) self.data.set(li, x, y, v);
        }
    }
    fn load(l: *c.State, self: *Terrain, list: bind.Table, layer: ?i64) !void {
        const li = try self.layerIdx(layer);
        const d = self.data;
        const n: usize = @intCast(d.cols * d.rows);
        if (c.lua_rawlen(l, list.idx) < n) return bind.fail("expected {d} cells, got {d}", .{ n, c.lua_rawlen(l, list.idx) });
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, list.idx, @intCast(i + 1));
            const v: u16 = @intCast(std.math.clamp(c.lua_tointegerx(l, -1, null), 0, 65535));
            c.lua_pop(l, 1);
            d.set(li, @intCast(i % @as(usize, @intCast(d.cols))), @intCast(i / @as(usize, @intCast(d.cols))), v);
        }
    }
    fn cells(l: *c.State, self: *Terrain, layer: ?i64) !bind.Pushed {
        const li = try self.layerIdx(layer);
        const data = self.data.layers[li];
        c.lua_createtable(l, @intCast(data.len), 0);
        for (data, 0..) |v, i| {
            c.lua_pushinteger(l, v);
            c.lua_rawseti(l, -2, @intCast(i + 1));
        }
        return .{ .n = 1 };
    }
    fn cellAt(self: *Terrain, x: f64, y: f64) struct { i32, i32 } {
        const d = self.data;
        const t: f64 = d.tile;
        return .{
            @intFromFloat(std.math.clamp(@floor((x - d.ox) / t), -1e9, 1e9)),
            @intFromFloat(std.math.clamp(@floor((y - d.oy) / t), -1e9, 1e9)),
        };
    }
    fn at(self: *Terrain, x: f64, y: f64, layer: ?i64) !struct { u16, i32, i32 } {
        const li = try self.layerIdx(layer);
        const cxy = cellAt(self, x, y);
        return .{ self.data.get(li, cxy[0], cxy[1]), cxy[0], cxy[1] };
    }
    fn size(self: *Terrain) struct { i32, i32 } {
        return .{ self.data.cols, self.data.rows };
    }
    fn tileSize(self: *Terrain) f32 {
        return self.data.tile;
    }
    fn pixelSize(self: *Terrain) struct { f32, f32 } {
        const d = self.data;
        return .{ @as(f32, @floatFromInt(d.cols)) * d.tile, @as(f32, @floatFromInt(d.rows)) * d.tile };
    }

    const CollideOpts = struct { solid: ?bind.Table = null, oneway: ?bind.Table = null, layer: ?i64 = null, physics_layer: u32 = 1 };

    fn readInts(l: *c.State, t: ?bind.Table, out: []i32) usize {
        const tbl = t orelse return 0;
        const n: usize = @min(@as(usize, @intCast(c.lua_rawlen(l, tbl.idx))), out.len);
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, tbl.idx, @intCast(i + 1));
            out[i] = @intCast(std.math.clamp(c.lua_tointegerx(l, -1, null), -2147483648, 2147483647));
            c.lua_pop(l, 1);
        }
        return n;
    }

    fn collide(l: *c.State, self: *Terrain, w: *physics.World, opts: ?CollideOpts) !void {
        const o = opts orelse CollideOpts{};
        const d = self.data;
        const li = try self.layerIdx(o.layer);
        var solid: [32]i32 = undefined;
        var oneway: [32]i32 = undefined;
        const ns = readInts(l, o.solid, &solid);
        const no = readInts(l, o.oneway, &oneway);
        try w.data.setGrid(d.cols, d.rows, d.tile, d.tile, d.ox, d.oy, d.layers[li], solid[0..ns], oneway[0..no], o.physics_layer);
        d.phys = w.data;
        d.phys_layer = li;
        // keep the physics world alive while it mirrors this terrain
        _ = c.lua_getiuservalue(l, 1, 1);
        c.lua_pushvalue(l, 2);
        c.lua_setfield(l, -2, "physics");
        c.lua_pop(l, 1);
    }

    const PathOpts = struct { costs: ?bind.Table = null, default: f32 = 1, layer: ?i64 = null };

    fn pathing(l: *c.State, self: *Terrain, g: *path.Grid, opts: ?PathOpts) !void {
        const o = opts orelse PathOpts{};
        const d = self.data;
        const li = try self.layerIdx(o.layer);
        if (g.data.cols != d.cols or g.data.rows != d.rows) return bind.fail("grid is {d}x{d}, terrain is {d}x{d}", .{ g.data.cols, g.data.rows, d.cols, d.rows });
        d.grid_costs.clearRetainingCapacity();
        d.grid_default = o.default;
        if (o.costs) |t| {
            c.lua_pushnil(l);
            while (c.lua_next(l, t.idx) != 0) {
                const k = c.lua_tointegerx(l, -2, null);
                const v: f32 = @floatCast(c.lua_tonumberx(l, -1, null));
                c.lua_pop(l, 1);
                try d.grid_costs.put(engine.gpa, @intCast(std.math.clamp(k, 0, 65535)), @max(0, v));
            }
        }
        d.grid = g.data;
        d.grid_layer = li;
        for (d.layers[li], 0..) |v, i| g.data.cost[i] = d.gridCost(v);
        _ = c.lua_getiuservalue(l, 1, 1);
        c.lua_pushvalue(l, 2);
        c.lua_setfield(l, -2, "grid");
        c.lua_pop(l, 1);
    }
    fn draw(self: *Terrain, x: f32, y: f32, w: f32, h: f32) !usize {
        return self.data.draw(x, y, w, h);
    }
    fn drawnCount(self: *Terrain) usize {
        return self.data.drawn;
    }
    fn count(self: *Terrain, v: u16, layer: ?i64) !usize {
        const li = try self.layerIdx(layer);
        var n: usize = 0;
        for (self.data.layers[li]) |x| {
            if (x == v) n += 1;
        }
        return n;
    }
    fn rgba(l: *c.State, self: *Terrain, palette: bind.Table, layer: ?i64) !bind.Pushed {
        const li = try self.layerIdx(layer);
        const data = self.data.layers[li];
        var colors: std.AutoHashMapUnmanaged(u16, rl.Color) = .empty;
        defer colors.deinit(engine.gpa);
        c.lua_pushnil(l);
        while (c.lua_next(l, palette.idx) != 0) {
            const k = c.lua_tointegerx(l, -2, null);
            if (bind.toColor(l, -1)) |col| try colors.put(engine.gpa, @intCast(std.math.clamp(k, 0, 65535)), col);
            c.lua_pop(l, 1);
        }
        const buf = try engine.gpa.alloc(u8, data.len * 4);
        defer engine.gpa.free(buf);
        for (data, 0..) |v, i| {
            const col = colors.get(v) orelse rl.Color{ .r = 0, .g = 0, .b = 0, .a = 0 };
            buf[i * 4 + 0] = col.r;
            buf[i * 4 + 1] = col.g;
            buf[i * 4 + 2] = col.b;
            buf[i * 4 + 3] = col.a;
        }
        bind.pushStr(l, buf);
        return .{ .n = 1 };
    }
    fn save(l: *c.State, self: *Terrain) !bind.Pushed {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(engine.gpa);
        try self.data.encode(&buf);
        bind.pushStr(l, buf.items);
        return .{ .n = 1 };
    }
    fn restore(self: *Terrain, bytes: []const u8) !void {
        self.data.decode(bytes) catch |err| return bind.fail("terrain: cannot restore ({s})", .{@errorName(err)});
    }
    fn hashLua(self: *Terrain) !i64 {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(engine.gpa);
        try self.data.encode(&buf);
        return @bitCast(std.hash.Wyhash.hash(0x7465726e, buf.items));
    }

    pub fn luaGc(self: *Terrain) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ module API
pub const lua_api = .{
    .new = newTerrain,
};

pub const lua_docs = .{
    .new = .{ "opts: {cols: integer, rows: integer, tile?: number, chunk?: integer, layers?: integer, x?: number, y?: number}", "moon.Terrain", "Create a terrain of cols x rows cells of `tile` pixels (default 32), drawn in chunks of `chunk` cells (default 16), with `layers` layers of values (default 1, at most 8), placed at (x, y)." },
};

const NewOpts = struct { cols: i32 = 0, rows: i32 = 0, tile: f32 = 32, chunk: i32 = 16, layers: i32 = 1, x: f32 = 0, y: f32 = 0 };

fn newTerrain(l: *c.State, opts: NewOpts) !bind.Pushed {
    if (opts.cols <= 0 or opts.rows <= 0) return bind.fail("terrain needs cols and rows", .{});
    if (@as(i64, opts.cols) * opts.rows > 64 * 1024 * 1024) return bind.fail("terrain too large", .{});
    if (opts.layers < 1 or opts.layers > max_layers) return bind.fail("layers must be 1..{d}", .{max_layers});
    const d = try TerrainData.init(opts.cols, opts.rows, @max(1, opts.tile), @max(1, opts.chunk), @intCast(opts.layers));
    d.ox = opts.x;
    d.oy = opts.y;
    _ = bind.pushUser(l, Terrain, .{ .data = d });
    c.lua_newtable(l); // the physics world / path grid it drives, kept alive
    _ = c.lua_setiuservalue(l, -2, 1);
    return .{ .n = 1 };
}

// ================================================================ tests
test "terrain set, overlays, dirty chunks and save" {
    const d = try TerrainData.init(40, 30, 16, 8, 2);
    defer {
        d.deinit();
        engine.gpa.destroy(d);
    }
    try d.types.append(engine.gpa, .{});
    try d.types.append(engine.gpa, .{ .defined = true, .slot = 0, .priority = 0 });
    try d.types.items[1].base.append(engine.gpa, .{ .x = 0, .y = 0, .width = 16, .height = 16 });
    try d.types.append(engine.gpa, .{ .defined = true, .slot = 0, .priority = 5 });
    try d.types.items[2].base.append(engine.gpa, .{ .x = 16, .y = 0, .width = 16, .height = 16 });
    d.types.items[2].edges[2] = .{ .x = 0, .y = 16, .width = 16, .height = 16 };
    for (0..30) |y| for (0..40) |x| d.set(0, @intCast(x), @intCast(y), 1);
    d.set(0, 5, 5, 2);
    try d.rebuild(0);
    // 64 base quads + one edge on (4,5) whose east neighbour is type 2
    try std.testing.expectEqual(@as(usize, 65), d.chunks[0].quads.items.len);
    try std.testing.expect(!d.chunks[0].dirty);
    d.set(0, 8, 0, 2); // first column of chunk 1: chunk 0 borders it
    try std.testing.expect(d.chunks[0].dirty);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(engine.gpa);
    try d.encode(&buf);
    d.set(1, 3, 3, 7);
    try d.decode(buf.items);
    try std.testing.expectEqual(@as(u16, 0), d.get(1, 3, 3));
    try std.testing.expectEqual(@as(u16, 2), d.get(0, 5, 5));
    // no real texture behind slot 0 in this test
    for (d.types.items) |*t| t.slot = null;
}
