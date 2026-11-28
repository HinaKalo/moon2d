//! moon.physics — deterministic axis-aligned collision for platformers, top-down games, shmups.
//!
//! Not a rigid-body simulator: bodies are rectangles that you move yourself with `world:move`.
//! A move is resolved one axis at a time (x then y) and is swept, so fast bodies never tunnel.
//! Kinds:
//!   solid   — blocks movers whose mask includes its layer (walls, platforms; `oneway` = only from above)
//!   actor   — moved with :move, does not block others (players, enemies, bullets)
//!   trigger — never blocks; reported in move results and :overlaps (pickups, doors, damage zones)
//! A world also has an optional tile grid (0 = empty, solid values, one-way values) that behaves like
//! solid bodies without allocating one per tile.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const lua_name = "physics";
pub const lua_types = .{World};

const eps: f32 = 1e-4;

pub const Kind = enum(u8) { solid, actor, trigger };

pub const Body = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    kind: Kind = .actor,
    layer: u32 = 1,
    mask: u32 = 0xFFFF_FFFF,
    oneway: bool = false,
    alive: bool = false,
    gen: u32 = 0,
    // cell range currently registered in the spatial hash
    c0x: i32 = 0,
    c0y: i32 = 0,
    c1x: i32 = -1,
    c1y: i32 = -1,
};

pub const Tiles = struct {
    cols: i32 = 0,
    rows: i32 = 0,
    tw: f32 = 16,
    th: f32 = 16,
    ox: f32 = 0,
    oy: f32 = 0,
    /// raw values as given
    cells: []i32 = &.{},
    /// 0 = empty, 1 = solid, 2 = oneway
    kinds: []u8 = &.{},
    solid_values: [32]i32 = undefined,
    n_solid: usize = 0,
    oneway_values: [32]i32 = undefined,
    n_oneway: usize = 0,
    layer: u32 = 1,

    fn classify(self: *const Tiles, v: i32) u8 {
        if (v == 0) return 0;
        for (self.oneway_values[0..self.n_oneway]) |o| if (o == v) return 2;
        if (self.n_solid == 0) return 1;
        for (self.solid_values[0..self.n_solid]) |s| if (s == v) return 1;
        return 0;
    }

    pub fn kindAt(self: *const Tiles, cx: i32, cy: i32) u8 {
        if (cx < 0 or cy < 0 or cx >= self.cols or cy >= self.rows) return 0;
        return self.kinds[@intCast(cy * self.cols + cx)];
    }
};

pub const Hit = struct {
    id: u32 = 0, // 0 = tile
    nx: f32 = 0,
    ny: f32 = 0,
    kind: Kind = .solid,
    tx: i32 = 0,
    ty: i32 = 0,
};

pub const WorldData = struct {
    bodies: std.ArrayList(Body) = .empty,
    free: std.ArrayList(u32) = .empty,
    cells: std.AutoHashMapUnmanaged(u64, std.ArrayList(u32)) = .empty,
    cell_size: f32 = 64,
    tiles: Tiles = .{},
    hits: std.ArrayList(Hit) = .empty,
    scratch: std.ArrayList(u32) = .empty,
    stamp: std.ArrayList(u32) = .empty,
    query_mark: u32 = 0,
    /// set during a move that should pass through one-way platforms (dropping down)
    ignore_oneway: bool = false,

    pub fn deinit(self: *WorldData) void {
        var it = self.cells.valueIterator();
        while (it.next()) |l| l.deinit(engine.gpa);
        self.cells.deinit(engine.gpa);
        self.bodies.deinit(engine.gpa);
        self.free.deinit(engine.gpa);
        self.hits.deinit(engine.gpa);
        self.scratch.deinit(engine.gpa);
        self.stamp.deinit(engine.gpa);
        engine.gpa.free(self.tiles.cells);
        engine.gpa.free(self.tiles.kinds);
    }

    fn key(cx: i32, cy: i32) u64 {
        return (@as(u64, @as(u32, @bitCast(cx))) << 32) | @as(u32, @bitCast(cy));
    }

    fn cellOf(self: *const WorldData, v: f32) i32 {
        return @intFromFloat(@floor(v / self.cell_size));
    }

    fn unregister(self: *WorldData, idx: u32) void {
        const b = &self.bodies.items[idx];
        var cy = b.c0y;
        while (cy <= b.c1y) : (cy += 1) {
            var cx = b.c0x;
            while (cx <= b.c1x) : (cx += 1) {
                if (self.cells.getPtr(key(cx, cy))) |list| {
                    for (list.items, 0..) |v, i| if (v == idx) {
                        _ = list.swapRemove(i);
                        break;
                    };
                }
            }
        }
        b.c1x = b.c0x - 1;
        b.c1y = b.c0y - 1;
    }

    fn register(self: *WorldData, idx: u32) !void {
        const b = &self.bodies.items[idx];
        const x0 = self.cellOf(b.x);
        const y0 = self.cellOf(b.y);
        const x1 = self.cellOf(b.x + @max(b.w, eps) - eps);
        const y1 = self.cellOf(b.y + @max(b.h, eps) - eps);
        if (x0 == b.c0x and y0 == b.c0y and x1 == b.c1x and y1 == b.c1y) return;
        self.unregister(idx);
        var cy = y0;
        while (cy <= y1) : (cy += 1) {
            var cx = x0;
            while (cx <= x1) : (cx += 1) {
                const gop = try self.cells.getOrPut(engine.gpa, key(cx, cy));
                if (!gop.found_existing) gop.value_ptr.* = .empty;
                try gop.value_ptr.append(engine.gpa, idx);
            }
        }
        const bb = &self.bodies.items[idx];
        bb.c0x = x0;
        bb.c0y = y0;
        bb.c1x = x1;
        bb.c1y = y1;
    }

    pub fn add(self: *WorldData, body: Body) !u32 {
        var b = body;
        b.alive = true;
        b.c0x = 0;
        b.c0y = 0;
        b.c1x = -1;
        b.c1y = -1;
        const idx: u32 = if (self.free.pop()) |i| i else blk: {
            try self.bodies.append(engine.gpa, .{ .x = 0, .y = 0, .w = 0, .h = 0 });
            try self.stamp.append(engine.gpa, 0);
            break :blk @intCast(self.bodies.items.len - 1);
        };
        b.gen = self.bodies.items[idx].gen +% 1;
        self.bodies.items[idx] = b;
        try self.register(idx);
        return idx;
    }

    /// Replace the tile grid from native data (moon.terrain); `solid`/`oneway` list cell values
    /// (empty solid = every non-zero value is solid).
    pub fn setGrid(self: *WorldData, cols: i32, rows: i32, tw: f32, th: f32, ox: f32, oy: f32, cells: []const u16, solid: []const i32, oneway: []const i32, layer: u32) !void {
        var t = &self.tiles;
        engine.gpa.free(t.cells);
        engine.gpa.free(t.kinds);
        t.* = .{ .cols = cols, .rows = rows, .tw = tw, .th = th, .ox = ox, .oy = oy, .layer = layer };
        t.n_solid = @min(solid.len, t.solid_values.len);
        @memcpy(t.solid_values[0..t.n_solid], solid[0..t.n_solid]);
        t.n_oneway = @min(oneway.len, t.oneway_values.len);
        @memcpy(t.oneway_values[0..t.n_oneway], oneway[0..t.n_oneway]);
        const n: usize = @intCast(cols * rows);
        t.cells = try engine.gpa.alloc(i32, n);
        t.kinds = try engine.gpa.alloc(u8, n);
        for (0..n) |i| {
            t.cells[i] = cells[i];
            t.kinds[i] = t.classify(t.cells[i]);
        }
    }

    /// Change one tile cell from native code (ignored outside the grid).
    pub fn setCell(self: *WorldData, cx: i32, cy: i32, v: i32) void {
        const t = &self.tiles;
        if (cx < 0 or cy < 0 or cx >= t.cols or cy >= t.rows) return;
        const i: usize = @intCast(cy * t.cols + cx);
        t.cells[i] = v;
        t.kinds[i] = t.classify(v);
    }

    pub fn remove(self: *WorldData, idx: u32) void {
        self.unregister(idx);
        self.bodies.items[idx].alive = false;
        self.free.append(engine.gpa, idx) catch {};
    }

    /// Collect bodies whose cells overlap the rectangle (deduplicated) into `scratch`.
    fn gather(self: *WorldData, x: f32, y: f32, w: f32, h: f32) void {
        self.scratch.clearRetainingCapacity();
        self.query_mark +%= 1;
        if (self.query_mark == 0) {
            @memset(self.stamp.items, 0);
            self.query_mark = 1;
        }
        const x0 = self.cellOf(x);
        const y0 = self.cellOf(y);
        const x1 = self.cellOf(x + @max(w, eps));
        const y1 = self.cellOf(y + @max(h, eps));
        var cy = y0;
        while (cy <= y1) : (cy += 1) {
            var cx = x0;
            while (cx <= x1) : (cx += 1) {
                const list = self.cells.get(key(cx, cy)) orelse continue;
                for (list.items) |idx| {
                    if (self.stamp.items[idx] == self.query_mark) continue;
                    self.stamp.items[idx] = self.query_mark;
                    self.scratch.append(engine.gpa, idx) catch return;
                }
            }
        }
    }

    fn blocks(mover: *const Body, other: *const Body) bool {
        return other.kind == .solid and (mover.mask & other.layer) != 0;
    }

    /// Move one axis; returns the distance actually travelled and appends contact hits.
    fn moveAxis(self: *WorldData, idx: u32, delta: f32, comptime axis_x: bool) f32 {
        if (delta == 0) return 0;
        const b = self.bodies.items[idx];
        // swept region
        var sx = b.x;
        var sy = b.y;
        var sw = b.w;
        var sh = b.h;
        if (axis_x) {
            if (delta > 0) sw += delta else {
                sx += delta;
                sw -= delta;
            }
        } else {
            if (delta > 0) sh += delta else {
                sy += delta;
                sh -= delta;
            }
        }
        var allowed = delta;
        const Candidate = struct { gap: f32, hit: Hit };
        var cands: [64]Candidate = undefined;
        var ncand: usize = 0;

        self.gather(sx, sy, sw, sh);
        for (self.scratch.items) |oi| {
            if (oi == idx) continue;
            const o = &self.bodies.items[oi];
            if (!o.alive or !blocks(&b, o)) continue;
            const gap = gapTo(b, o.x, o.y, o.w, o.h, delta, axis_x) orelse continue;
            if (o.oneway and (self.ignore_oneway or axis_x or delta < 0 or b.y + b.h > o.y + eps)) continue;
            if (ncand < cands.len) {
                cands[ncand] = .{ .gap = gap, .hit = .{ .id = oi + 1, .kind = .solid } };
                ncand += 1;
            }
            if (delta > 0) allowed = @min(allowed, gap) else allowed = @max(allowed, gap);
        }
        // tiles
        const t = &self.tiles;
        if (t.cols > 0 and (b.mask & t.layer) != 0) {
            const tx0: i32 = @intFromFloat(@floor((sx - t.ox) / t.tw));
            const ty0: i32 = @intFromFloat(@floor((sy - t.oy) / t.th));
            const tx1: i32 = @intFromFloat(@floor((sx + sw - eps - t.ox) / t.tw));
            const ty1: i32 = @intFromFloat(@floor((sy + sh - eps - t.oy) / t.th));
            var ty = @max(ty0, 0);
            while (ty <= @min(ty1, t.rows - 1)) : (ty += 1) {
                var tx = @max(tx0, 0);
                while (tx <= @min(tx1, t.cols - 1)) : (tx += 1) {
                    const k = t.kindAt(tx, ty);
                    if (k == 0) continue;
                    const cx = t.ox + @as(f32, @floatFromInt(tx)) * t.tw;
                    const cy = t.oy + @as(f32, @floatFromInt(ty)) * t.th;
                    if (k == 2 and (self.ignore_oneway or axis_x or delta < 0 or b.y + b.h > cy + eps)) continue;
                    const gap = gapTo(b, cx, cy, t.tw, t.th, delta, axis_x) orelse continue;
                    if (ncand < cands.len) {
                        cands[ncand] = .{ .gap = gap, .hit = .{ .id = 0, .kind = .solid, .tx = tx, .ty = ty } };
                        ncand += 1;
                    }
                    if (delta > 0) allowed = @min(allowed, gap) else allowed = @max(allowed, gap);
                }
            }
        }
        // contacts at the final distance
        if (allowed != delta) {
            for (cands[0..ncand]) |cd| {
                if (@abs(cd.gap - allowed) > eps * 10) continue;
                var h = cd.hit;
                if (axis_x) h.nx = if (delta > 0) -1 else 1 else h.ny = if (delta > 0) -1 else 1;
                self.hits.append(engine.gpa, h) catch {};
            }
        }
        var bm = &self.bodies.items[idx];
        if (axis_x) bm.x += allowed else bm.y += allowed;
        return allowed;
    }

    /// Distance the mover can travel along the axis before touching the rectangle, or null when the
    /// rectangle is not in the way (no overlap on the other axis, behind the mover, or already overlapping).
    fn gapTo(b: Body, ox: f32, oy: f32, ow: f32, oh: f32, delta: f32, comptime axis_x: bool) ?f32 {
        if (axis_x) {
            if (!(oy < b.y + b.h - eps and oy + oh > b.y + eps)) return null;
            if (delta > 0) {
                const gap = ox - (b.x + b.w);
                if (gap < -eps) return null;
                return @max(0, gap);
            } else {
                const gap = (ox + ow) - b.x;
                if (gap > eps) return null;
                return @min(0, gap);
            }
        } else {
            if (!(ox < b.x + b.w - eps and ox + ow > b.x + eps)) return null;
            if (delta > 0) {
                const gap = oy - (b.y + b.h);
                if (gap < -eps) return null;
                return @max(0, gap);
            } else {
                const gap = (oy + oh) - b.y;
                if (gap > eps) return null;
                return @min(0, gap);
            }
        }
    }

    pub fn move(self: *WorldData, idx: u32, dx: f32, dy: f32) !void {
        self.hits.clearRetainingCapacity();
        _ = self.moveAxis(idx, dx, true);
        _ = self.moveAxis(idx, dy, false);
        try self.register(idx);
        // triggers overlapped at the destination
        const b = self.bodies.items[idx];
        self.gather(b.x, b.y, b.w, b.h);
        for (self.scratch.items) |oi| {
            if (oi == idx) continue;
            const o = &self.bodies.items[oi];
            if (!o.alive or o.kind != .trigger or (b.mask & o.layer) == 0) continue;
            if (overlaps(b.x, b.y, b.w, b.h, o.x, o.y, o.w, o.h)) try self.hits.append(engine.gpa, .{ .id = oi + 1, .kind = .trigger });
        }
    }

    /// True when the rectangle overlaps no solid (non one-way) body or solid tile matching `mask`.
    pub fn isFree(self: *WorldData, x: f32, y: f32, w: f32, h: f32, mask: u32, skip: ?u32) bool {
        self.gather(x, y, w, h);
        for (self.scratch.items) |oi| {
            if (skip != null and oi == skip.?) continue;
            const o = &self.bodies.items[oi];
            if (!o.alive or o.kind != .solid or o.oneway or (mask & o.layer) == 0) continue;
            if (overlaps(x, y, w, h, o.x, o.y, o.w, o.h)) return false;
        }
        const t = &self.tiles;
        if (t.cols > 0 and (mask & t.layer) != 0) {
            const tx0: i32 = @intFromFloat(@floor((x + eps - t.ox) / t.tw));
            const ty0: i32 = @intFromFloat(@floor((y + eps - t.oy) / t.th));
            const tx1: i32 = @intFromFloat(@floor((x + w - eps - t.ox) / t.tw));
            const ty1: i32 = @intFromFloat(@floor((y + h - eps - t.oy) / t.th));
            var ty = ty0;
            while (ty <= ty1) : (ty += 1) {
                var tx = tx0;
                while (tx <= tx1) : (tx += 1) if (t.kindAt(tx, ty) == 1) return false;
            }
        }
        return true;
    }

    pub fn grounded(self: *WorldData, idx: u32) bool {
        const saved = self.bodies.items[idx];
        self.hits.clearRetainingCapacity();
        const moved = self.moveAxis(idx, 0.5, false);
        self.bodies.items[idx].y = saved.y;
        self.hits.clearRetainingCapacity();
        return moved < 0.5 - eps;
    }
};

pub fn overlaps(ax: f32, ay: f32, aw: f32, ah: f32, bx: f32, by: f32, bw: f32, bh: f32) bool {
    return ax < bx + bw - eps and ax + aw > bx + eps and ay < by + bh - eps and ay + ah > by + eps;
}

// ================================================================ Lua type
pub const World = struct {
    pub const lua_meta = "moon.World";
    data: *WorldData,

    pub const lua_methods = .{
        .add = add,
        .remove = remove,
        .has = has,
        .rect = rect,
        .set_rect = setRect,
        .data = getData,
        .set_data = setData,
        .kind = kindOf,
        .move = move,
        .grounded = grounded,
        .free = free,
        .query = query,
        .query_point = queryPoint,
        .overlaps = overlapsLua,
        .raycast = raycast,
        .set_tiles = setTiles,
        .set_tile = setTile,
        .tile_at = tileAt,
        .count = count,
        .debug_draw = debugDraw,
    };
    pub const lua_docs = .{
        .add = .{ "x: number, y: number, w: number, h: number, opts?: {kind?: 'solid'|'actor'|'trigger', layer?: integer, mask?: integer, oneway?: boolean, data?: any}", "integer", "Add a body; returns its id. `layer` is a bit set; the body collides with others whose layer intersects its `mask`." },
        .remove = .{ "id: integer", "", "Remove a body." },
        .has = .{ "id: integer", "boolean", "The id refers to a live body." },
        .rect = .{ "id: integer", "number, number, number, number", "x, y, w, h of a body." },
        .set_rect = .{ "id: integer, x: number, y: number, w?: number, h?: number", "", "Teleport/resize without collision." },
        .data = .{ "id: integer", "any", "User data attached with opts.data." },
        .set_data = .{ "id: integer, data: any", "", "Attach user data to a body." },
        .kind = .{ "id: integer", "'solid'|'actor'|'trigger'", "Body kind." },
        .move = .{ "id: integer, dx: number, dy: number, ignore_oneway?: boolean", "number, number, table?", "Move with collision. Returns the new x, y and, if anything was touched, a list of hits {id, data, nx, ny, kind, tile, tx, ty, value} (id = 0 for tiles). ignore_oneway drops through one-way platforms." },
        .free = .{ "x: number, y: number, w: number, h: number, mask?: integer, ignore?: integer", "boolean", "No solid body (except `ignore`) or solid tile overlaps the rectangle." },
        .grounded = .{ "id: integer", "boolean", "Standing on something solid (checks 0.5px below)." },
        .query = .{ "x: number, y: number, w: number, h: number, mask?: integer", "integer[]", "Ids of bodies overlapping a rectangle." },
        .query_point = .{ "x: number, y: number, mask?: integer", "integer[]", "Ids of bodies containing a point." },
        .overlaps = .{ "id: integer", "integer[]", "Ids of bodies (any kind) overlapping this one." },
        .raycast = .{ "x1: number, y1: number, x2: number, y2: number, mask?: integer", "{id: integer, x: number, y: number, nx: number, ny: number, dist: number, tile: boolean}?", "First solid body or tile hit by the segment." },
        .set_tiles = .{ "cols: integer, rows: integer, tile_w: number, tile_h: number, cells: integer[], opts?: {x?: number, y?: number, solid?: integer[], oneway?: integer[], layer?: integer}", "", "Collision grid (row-major). By default every non-zero cell is solid." },
        .set_tile = .{ "cx: integer, cy: integer, value: integer", "", "Change one cell (0-based cell coordinates)." },
        .tile_at = .{ "x: number, y: number", "integer, integer, integer", "Cell value at a world position, and its cell coordinates." },
        .count = .{ "", "integer", "Number of live bodies." },
        .debug_draw = .{ "", "", "Outline bodies and solid tiles (solid = red, actor = green, trigger = yellow)." },
    };

    fn idx(self: *World, id: i64) !u32 {
        const i = id & 0xFFFFF;
        const gen: u32 = @intCast(id >> 20);
        if (i < 1 or i > self.data.bodies.items.len) return bind.fail("invalid body id {d}", .{id});
        const b = &self.data.bodies.items[@intCast(i - 1)];
        if (!b.alive or (b.gen & 0x7FF) != gen) return bind.fail("body {d} was removed", .{id});
        return @intCast(i - 1);
    }

    fn idOf(self: *World, index: u32) i64 {
        return @as(i64, index + 1) | (@as(i64, self.data.bodies.items[index].gen & 0x7FF) << 20);
    }

    const AddOpts = struct {
        kind: Kind = .solid,
        layer: u32 = 1,
        mask: u32 = 0xFFFF_FFFF,
        oneway: bool = false,
        data: ?bind.Index = null,
    };

    fn add(l: *c.State, self: *World, x: f32, y: f32, w: f32, h: f32, opts: ?AddOpts) !i64 {
        const o = opts orelse AddOpts{};
        const i = try self.data.add(.{ .x = x, .y = y, .w = @max(0, w), .h = @max(0, h), .kind = o.kind, .layer = o.layer, .mask = o.mask, .oneway = o.oneway });
        const id = self.idOf(i);
        if (o.data != null) {
            // opts table is arg 6; fetch .data from it into the uservalue table
            _ = c.lua_getiuservalue(l, 1, 1);
            _ = c.lua_getfield(l, 6, "data");
            c.lua_rawseti(l, -2, id);
            c.lua_pop(l, 1);
        }
        return id;
    }
    fn remove(l: *c.State, self: *World, id: i64) !void {
        self.data.remove(try self.idx(id));
        _ = c.lua_getiuservalue(l, 1, 1);
        c.lua_pushnil(l);
        c.lua_rawseti(l, -2, id);
        c.lua_pop(l, 1);
    }
    fn has(self: *World, id: i64) bool {
        _ = self.idx(id) catch return false;
        return true;
    }
    fn rect(self: *World, id: i64) !struct { f32, f32, f32, f32 } {
        const b = self.data.bodies.items[try self.idx(id)];
        return .{ b.x, b.y, b.w, b.h };
    }
    fn setRect(self: *World, id: i64, x: f32, y: f32, w: ?f32, h: ?f32) !void {
        const i = try self.idx(id);
        var b = &self.data.bodies.items[i];
        b.x = x;
        b.y = y;
        if (w) |v| b.w = @max(0, v);
        if (h) |v| b.h = @max(0, v);
        try self.data.register(i);
    }
    fn pushData(l: *c.State, id: i64) void {
        _ = c.lua_getiuservalue(l, 1, 1);
        _ = c.lua_rawgeti(l, -1, id);
        c.lua_remove(l, -2);
    }
    fn getData(l: *c.State, self: *World, id: i64) !bind.Pushed {
        _ = try self.idx(id);
        pushData(l, id);
        return .{ .n = 1 };
    }
    fn setData(l: *c.State, self: *World, id: i64, v: bind.Any) !void {
        _ = try self.idx(id);
        _ = c.lua_getiuservalue(l, 1, 1);
        c.lua_pushvalue(l, v.idx);
        c.lua_rawseti(l, -2, id);
        c.lua_pop(l, 1);
    }
    fn kindOf(self: *World, id: i64) !Kind {
        return self.data.bodies.items[try self.idx(id)].kind;
    }
    fn move(l: *c.State, self: *World, id: i64, dx: f32, dy: f32, ignore_oneway: ?bool) !bind.Pushed {
        const i = try self.idx(id);
        self.data.ignore_oneway = ignore_oneway orelse false;
        defer self.data.ignore_oneway = false;
        try self.data.move(i, dx, dy);
        const b = self.data.bodies.items[i];
        c.lua_pushnumber(l, b.x);
        c.lua_pushnumber(l, b.y);
        if (self.data.hits.items.len == 0) return .{ .n = 2 };
        c.lua_createtable(l, @intCast(self.data.hits.items.len), 0);
        for (self.data.hits.items, 0..) |h, k| {
            c.lua_createtable(l, 0, 8);
            const hid: i64 = if (h.id == 0) 0 else self.idOf(h.id - 1);
            bind.setInt(l, -1, "id", hid);
            bind.setNum(l, -1, "nx", h.nx);
            bind.setNum(l, -1, "ny", h.ny);
            bind.setStr(l, -1, "kind", @tagName(h.kind));
            bind.setBool(l, -1, "tile", h.id == 0);
            if (h.id == 0) {
                bind.setInt(l, -1, "tx", h.tx);
                bind.setInt(l, -1, "ty", h.ty);
                bind.setInt(l, -1, "value", self.data.tiles.cells[@intCast(h.ty * self.data.tiles.cols + h.tx)]);
            } else {
                pushData(l, hid);
                c.lua_setfield(l, -2, "data");
            }
            c.lua_rawseti(l, -2, @intCast(k + 1));
        }
        return .{ .n = 3 };
    }
    fn grounded(self: *World, id: i64) !bool {
        return self.data.grounded(try self.idx(id));
    }
    fn free(self: *World, x: f32, y: f32, w: f32, h: f32, mask: ?u32, ignore: ?i64) !bool {
        const skip: ?u32 = if (ignore) |id| try self.idx(id) else null;
        return self.data.isFree(x, y, w, h, mask orelse 0xFFFF_FFFF, skip);
    }
    fn pushIds(l: *c.State, self: *World, list: []const u32) void {
        c.lua_createtable(l, @intCast(list.len), 0);
        for (list, 0..) |i, k| {
            c.lua_pushinteger(l, self.idOf(i));
            c.lua_rawseti(l, -2, @intCast(k + 1));
        }
    }
    fn query(l: *c.State, self: *World, x: f32, y: f32, w: f32, h: f32, mask: ?u32) bind.Pushed {
        const m = mask orelse 0xFFFF_FFFF;
        self.data.gather(x, y, w, h);
        var out: std.ArrayList(u32) = .empty;
        defer out.deinit(engine.gpa);
        for (self.data.scratch.items) |i| {
            const b = self.data.bodies.items[i];
            if (b.alive and (b.layer & m) != 0 and overlaps(x, y, w, h, b.x, b.y, b.w, b.h)) out.append(engine.gpa, i) catch {};
        }
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
        pushIds(l, self, out.items);
        return .{ .n = 1 };
    }
    fn queryPoint(l: *c.State, self: *World, x: f32, y: f32, mask: ?u32) bind.Pushed {
        const m = mask orelse 0xFFFF_FFFF;
        self.data.gather(x, y, 0, 0);
        var out: std.ArrayList(u32) = .empty;
        defer out.deinit(engine.gpa);
        for (self.data.scratch.items) |i| {
            const b = self.data.bodies.items[i];
            if (b.alive and (b.layer & m) != 0 and x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h) out.append(engine.gpa, i) catch {};
        }
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
        pushIds(l, self, out.items);
        return .{ .n = 1 };
    }
    fn overlapsLua(l: *c.State, self: *World, id: i64) !bind.Pushed {
        const i = try self.idx(id);
        const b = self.data.bodies.items[i];
        self.data.gather(b.x, b.y, b.w, b.h);
        var out: std.ArrayList(u32) = .empty;
        defer out.deinit(engine.gpa);
        for (self.data.scratch.items) |o| {
            if (o == i) continue;
            const ob = self.data.bodies.items[o];
            if (ob.alive and overlaps(b.x, b.y, b.w, b.h, ob.x, ob.y, ob.w, ob.h)) out.append(engine.gpa, o) catch {};
        }
        std.mem.sort(u32, out.items, {}, std.sort.asc(u32));
        pushIds(l, self, out.items);
        return .{ .n = 1 };
    }
    fn raycast(l: *c.State, self: *World, x1: f32, y1: f32, x2: f32, y2: f32, mask: ?u32) bind.Pushed {
        const r = castRay(self.data, x1, y1, x2, y2, mask orelse 0xFFFF_FFFF);
        const hit = r orelse {
            c.lua_pushnil(l);
            return .{ .n = 1 };
        };
        c.lua_createtable(l, 0, 7);
        bind.setInt(l, -1, "id", if (hit.body) |b| self.idOf(b) else 0);
        bind.setNum(l, -1, "x", hit.x);
        bind.setNum(l, -1, "y", hit.y);
        bind.setNum(l, -1, "nx", hit.nx);
        bind.setNum(l, -1, "ny", hit.ny);
        bind.setNum(l, -1, "dist", hit.dist);
        bind.setBool(l, -1, "tile", hit.body == null);
        return .{ .n = 1 };
    }

    const TileOpts = struct {
        x: f32 = 0,
        y: f32 = 0,
        solid: ?bind.Table = null,
        oneway: ?bind.Table = null,
        layer: u32 = 1,
    };

    fn setTiles(l: *c.State, self: *World, cols: i32, rows: i32, tw: f32, th: f32, cells: bind.Table, opts: ?TileOpts) !void {
        if (cols <= 0 or rows <= 0 or tw <= 0 or th <= 0) return bind.fail("invalid tile grid size", .{});
        const o = opts orelse TileOpts{};
        var t = &self.data.tiles;
        engine.gpa.free(t.cells);
        engine.gpa.free(t.kinds);
        t.* = .{ .cols = cols, .rows = rows, .tw = tw, .th = th, .ox = o.x, .oy = o.y, .layer = o.layer };
        const n: usize = @intCast(cols * rows);
        t.cells = try engine.gpa.alloc(i32, n);
        t.kinds = try engine.gpa.alloc(u8, n);
        if (o.solid) |s| t.n_solid = readInts(l, s.idx, &t.solid_values);
        if (o.oneway) |s| t.n_oneway = readInts(l, s.idx, &t.oneway_values);
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, cells.idx, @intCast(i + 1));
            t.cells[i] = @intCast(c.lua_tointegerx(l, -1, null));
            c.lua_pop(l, 1);
            t.kinds[i] = t.classify(t.cells[i]);
        }
    }
    fn readInts(l: *c.State, idx_t: c_int, out: []i32) usize {
        const n: usize = @min(@as(usize, @intCast(c.lua_rawlen(l, idx_t))), out.len);
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, idx_t, @intCast(i + 1));
            out[i] = @intCast(c.lua_tointegerx(l, -1, null));
            c.lua_pop(l, 1);
        }
        return n;
    }
    fn setTile(self: *World, cx: i32, cy: i32, v: i32) !void {
        const t = &self.data.tiles;
        if (cx < 0 or cy < 0 or cx >= t.cols or cy >= t.rows) return bind.fail("cell {d},{d} outside grid", .{ cx, cy });
        const i: usize = @intCast(cy * t.cols + cx);
        t.cells[i] = v;
        t.kinds[i] = t.classify(v);
    }
    fn tileAt(self: *World, x: f32, y: f32) struct { i32, i32, i32 } {
        const t = &self.data.tiles;
        if (t.cols == 0) return .{ 0, 0, 0 };
        const cx: i32 = @intFromFloat(@floor((x - t.ox) / t.tw));
        const cy: i32 = @intFromFloat(@floor((y - t.oy) / t.th));
        if (cx < 0 or cy < 0 or cx >= t.cols or cy >= t.rows) return .{ 0, cx, cy };
        return .{ t.cells[@intCast(cy * t.cols + cx)], cx, cy };
    }
    fn count(self: *World) usize {
        return self.data.bodies.items.len - self.data.free.items.len;
    }
    fn debugDraw(self: *World) void {
        if (!engine.canDraw()) return;
        const t = &self.data.tiles;
        var ty: i32 = 0;
        while (ty < t.rows) : (ty += 1) {
            var tx: i32 = 0;
            while (tx < t.cols) : (tx += 1) {
                const k = t.kindAt(tx, ty);
                if (k == 0) continue;
                const r: rl.Rectangle = .{ .x = t.ox + @as(f32, @floatFromInt(tx)) * t.tw, .y = t.oy + @as(f32, @floatFromInt(ty)) * t.th, .width = t.tw, .height = t.th };
                if (k == 1) rl.drawRectangleLinesEx(r, 1, .{ .r = 255, .g = 80, .b = 80, .a = 120 }) else rl.drawLineEx(.{ .x = r.x, .y = r.y }, .{ .x = r.x + r.width, .y = r.y }, 1, .{ .r = 255, .g = 160, .b = 80, .a = 200 });
            }
        }
        for (self.data.bodies.items) |b| {
            if (!b.alive) continue;
            const col: rl.Color = switch (b.kind) {
                .solid => .{ .r = 255, .g = 80, .b = 80, .a = 220 },
                .actor => .{ .r = 80, .g = 255, .b = 120, .a = 220 },
                .trigger => .{ .r = 255, .g = 230, .b = 60, .a = 200 },
            };
            rl.drawRectangleLinesEx(.{ .x = b.x, .y = b.y, .width = b.w, .height = b.h }, 1, col);
        }
    }

    pub fn luaGc(self: *World) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ---------------------------------------------------------------- raycast
const RayHit = struct { x: f32, y: f32, nx: f32, ny: f32, dist: f32, body: ?u32 };

fn segAabb(x1: f32, y1: f32, dx: f32, dy: f32, bx: f32, by: f32, bw: f32, bh: f32) ?struct { t: f32, nx: f32, ny: f32 } {
    var tmin: f32 = 0;
    var tmax: f32 = 1;
    var nx: f32 = 0;
    var ny: f32 = 0;
    // x slab
    if (@abs(dx) < 1e-9) {
        if (x1 < bx or x1 > bx + bw) return null;
    } else {
        var t1 = (bx - x1) / dx;
        var t2 = (bx + bw - x1) / dx;
        var n: f32 = -1;
        if (t1 > t2) {
            std.mem.swap(f32, &t1, &t2);
            n = 1;
        }
        if (t1 > tmin) {
            tmin = t1;
            nx = n;
            ny = 0;
        }
        tmax = @min(tmax, t2);
        if (tmin > tmax) return null;
    }
    if (@abs(dy) < 1e-9) {
        if (y1 < by or y1 > by + bh) return null;
    } else {
        var t1 = (by - y1) / dy;
        var t2 = (by + bh - y1) / dy;
        var n: f32 = -1;
        if (t1 > t2) {
            std.mem.swap(f32, &t1, &t2);
            n = 1;
        }
        if (t1 > tmin) {
            tmin = t1;
            nx = 0;
            ny = n;
        }
        tmax = @min(tmax, t2);
        if (tmin > tmax) return null;
    }
    return .{ .t = tmin, .nx = nx, .ny = ny };
}

pub fn castRay(w: *WorldData, x1: f32, y1: f32, x2: f32, y2: f32, mask: u32) ?RayHit {
    const dx = x2 - x1;
    const dy = y2 - y1;
    const len = @sqrt(dx * dx + dy * dy);
    var best: ?RayHit = null;
    var best_t: f32 = 2;
    w.gather(@min(x1, x2), @min(y1, y2), @abs(dx), @abs(dy));
    for (w.scratch.items) |i| {
        const b = w.bodies.items[i];
        if (!b.alive or b.kind != .solid or (b.layer & mask) == 0 or b.oneway) continue;
        if (segAabb(x1, y1, dx, dy, b.x, b.y, b.w, b.h)) |h| {
            if (h.t < best_t) {
                best_t = h.t;
                best = .{ .x = x1 + dx * h.t, .y = y1 + dy * h.t, .nx = h.nx, .ny = h.ny, .dist = h.t * len, .body = i };
            }
        }
    }
    // tiles: step through cells along the segment (DDA)
    const t = &w.tiles;
    if (t.cols > 0 and (t.layer & mask) != 0) {
        var cx: i32 = @intFromFloat(@floor((x1 - t.ox) / t.tw));
        var cy: i32 = @intFromFloat(@floor((y1 - t.oy) / t.th));
        const step_x: i32 = if (dx > 0) 1 else -1;
        const step_y: i32 = if (dy > 0) 1 else -1;
        const inv_dx = if (dx != 0) 1 / @abs(dx) else std.math.inf(f32);
        const inv_dy = if (dy != 0) 1 / @abs(dy) else std.math.inf(f32);
        const next_x = t.ox + @as(f32, @floatFromInt(cx + @as(i32, if (dx > 0) 1 else 0))) * t.tw;
        const next_y = t.oy + @as(f32, @floatFromInt(cy + @as(i32, if (dy > 0) 1 else 0))) * t.th;
        var t_max_x = if (dx != 0) @abs(next_x - x1) * inv_dx else std.math.inf(f32);
        var t_max_y = if (dy != 0) @abs(next_y - y1) * inv_dy else std.math.inf(f32);
        const t_dx = t.tw * inv_dx;
        const t_dy = t.th * inv_dy;
        var t_cur: f32 = 0;
        var nx: f32 = 0;
        var ny: f32 = 0;
        var guard: u32 = 0;
        while (t_cur <= 1 and t_cur < best_t and guard < 100000) : (guard += 1) {
            if (t.kindAt(cx, cy) == 1 and t_cur > 0) {
                best_t = t_cur;
                best = .{ .x = x1 + dx * t_cur, .y = y1 + dy * t_cur, .nx = nx, .ny = ny, .dist = t_cur * len, .body = null };
                break;
            }
            if (t_max_x < t_max_y) {
                t_cur = t_max_x;
                t_max_x += t_dx;
                cx += step_x;
                nx = @floatFromInt(-step_x);
                ny = 0;
            } else {
                t_cur = t_max_y;
                t_max_y += t_dy;
                cy += step_y;
                nx = 0;
                ny = @floatFromInt(-step_y);
            }
        }
    }
    return best;
}

// ================================================================ module API
pub const lua_api = .{
    .world = newWorld,
    .overlap = overlapLua,
};

pub const lua_docs = .{
    .world = .{ "opts?: {cell_size?: number}", "moon.World", "Create a collision world (spatial hash cell size default 64)." },
    .overlap = .{ "ax: number, ay: number, aw: number, ah: number, bx: number, by: number, bw: number, bh: number", "boolean", "Rectangle overlap test." },
};

const WorldOpts = struct { cell_size: f32 = 64 };

fn newWorld(l: *c.State, opts: ?WorldOpts) !bind.Pushed {
    const d = try engine.gpa.create(WorldData);
    d.* = .{ .cell_size = @max(4, (opts orelse WorldOpts{}).cell_size) };
    _ = bind.pushUser(l, World, .{ .data = d });
    c.lua_newtable(l);
    _ = c.lua_setiuservalue(l, -2, 1);
    return .{ .n = 1 };
}

fn overlapLua(ax: f32, ay: f32, aw: f32, ah: f32, bx: f32, by: f32, bw: f32, bh: f32) bool {
    return overlaps(ax, ay, aw, ah, bx, by, bw, bh);
}

// ================================================================ tests
fn testWorld() *WorldData {
    const d = engine.gpa.create(WorldData) catch unreachable;
    d.* = .{ .cell_size = 32 };
    return d;
}

test "move stops at walls and reports contact" {
    const w = testWorld();
    defer {
        w.deinit();
        engine.gpa.destroy(w);
    }
    _ = try w.add(.{ .x = 100, .y = 0, .w = 10, .h = 100, .kind = .solid });
    const p = try w.add(.{ .x = 0, .y = 10, .w = 10, .h = 10, .kind = .actor });
    try w.move(p, 500, 0); // fast: must not tunnel
    try std.testing.expectApproxEqAbs(@as(f32, 90), w.bodies.items[p].x, 1e-3);
    try std.testing.expectEqual(@as(usize, 1), w.hits.items.len);
    try std.testing.expectEqual(@as(f32, -1), w.hits.items[0].nx);
    // sliding along the wall vertically is free
    try w.move(p, 5, 20);
    try std.testing.expectApproxEqAbs(@as(f32, 90), w.bodies.items[p].x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 30), w.bodies.items[p].y, 1e-3);
}

test "corner: touching edges do not block the other axis" {
    const w = testWorld();
    defer {
        w.deinit();
        engine.gpa.destroy(w);
    }
    _ = try w.add(.{ .x = 0, .y = 20, .w = 100, .h = 10, .kind = .solid }); // floor
    const p = try w.add(.{ .x = 0, .y = 10, .w = 10, .h = 10, .kind = .actor }); // standing on it
    try w.move(p, 50, 0); // walking along the floor
    try std.testing.expectApproxEqAbs(@as(f32, 50), w.bodies.items[p].x, 1e-3);
    try std.testing.expect(w.grounded(p));
    try w.move(p, 0, 5); // cannot sink
    try std.testing.expectApproxEqAbs(@as(f32, 10), w.bodies.items[p].y, 1e-3);
}

test "one-way platforms only block from above" {
    const w = testWorld();
    defer {
        w.deinit();
        engine.gpa.destroy(w);
    }
    _ = try w.add(.{ .x = 0, .y = 50, .w = 100, .h = 4, .kind = .solid, .oneway = true });
    const p = try w.add(.{ .x = 10, .y = 60, .w = 10, .h = 10, .kind = .actor });
    try w.move(p, 0, -40); // jump up through it
    try std.testing.expectApproxEqAbs(@as(f32, 20), w.bodies.items[p].y, 1e-3);
    try w.move(p, 0, 100); // fall onto it
    try std.testing.expectApproxEqAbs(@as(f32, 40), w.bodies.items[p].y, 1e-3);
}

test "tile grid collision and raycast" {
    const w = testWorld();
    defer {
        w.deinit();
        engine.gpa.destroy(w);
    }
    // 4x3 grid, bottom row solid
    w.tiles = .{ .cols = 4, .rows = 3, .tw = 16, .th = 16 };
    w.tiles.cells = try engine.gpa.alloc(i32, 12);
    w.tiles.kinds = try engine.gpa.alloc(u8, 12);
    for (0..12) |i| {
        w.tiles.cells[i] = if (i >= 8) 1 else 0;
        w.tiles.kinds[i] = w.tiles.classify(w.tiles.cells[i]);
    }
    const p = try w.add(.{ .x = 4, .y = 0, .w = 8, .h = 8, .kind = .actor });
    try w.move(p, 0, 100);
    try std.testing.expectApproxEqAbs(@as(f32, 24), w.bodies.items[p].y, 1e-3);
    try std.testing.expectEqual(@as(u32, 0), w.hits.items[0].id);
    const hit = castRay(w, 8, 0, 8, 100, 0xFFFF_FFFF).?;
    try std.testing.expectApproxEqAbs(@as(f32, 32), hit.y, 1e-3);
    try std.testing.expectEqual(@as(f32, -1), hit.ny);
}

test "triggers are reported, not blocking" {
    const w = testWorld();
    defer {
        w.deinit();
        engine.gpa.destroy(w);
    }
    const coin = try w.add(.{ .x = 30, .y = 0, .w = 8, .h = 8, .kind = .trigger });
    const p = try w.add(.{ .x = 0, .y = 0, .w = 8, .h = 8, .kind = .actor });
    try w.move(p, 30, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 30), w.bodies.items[p].x, 1e-3);
    try std.testing.expectEqual(@as(usize, 1), w.hits.items.len);
    try std.testing.expectEqual(coin + 1, w.hits.items[0].id);
    try std.testing.expectEqual(Kind.trigger, w.hits.items[0].kind);
}
