//! moon.space — spatial index and chunk activity for large worlds.
//!
//! A Space keeps entity tables by id together with their position in a uniform grid of buckets
//! (`cell` pixels) and in chunks (`chunk` pixels). It answers rectangle and circle queries without
//! scanning every entity, and decides each tick which entities are awake: an entity is active when
//! its chunk is within `radius` chunks (Chebyshev distance) of an anchor — an entity flagged
//! `anchor` (players) or a point set with `set_points` (cameras) — or when it is `always_active`.
//! Without any anchor every entity is active.
//!
//! Positions are read from the entity tables (`id`, `x`, `y`) when an entity is added, updated or
//! synced; everything is f64 and results are ordered by id (or by distance, then id), so the same
//! calls give the same answers on every platform.
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const lua_name = "space";
pub const lua_types = .{Space};

pub const flag_always: u8 = 1;
pub const flag_anchor: u8 = 2;
pub const flag_draw: u8 = 4;

pub const Entry = struct {
    id: i64,
    x: f64,
    y: f64,
    /// bucket cell
    bx: i32,
    by: i32,
    flags: u8,
    asleep: bool,
    alive: bool,
};

pub const SpaceData = struct {
    entries: std.ArrayList(Entry) = .empty,
    free: std.ArrayList(u32) = .empty,
    by_id: std.AutoHashMapUnmanaged(i64, u32) = .empty,
    buckets: std.AutoHashMapUnmanaged(u64, std.ArrayList(u32)) = .empty,
    /// slots with flag_anchor or flag_draw (kept apart so they are found without a scan)
    anchors: std.ArrayList(u32) = .empty,
    always_draw: std.ArrayList(u32) = .empty,
    points: std.ArrayList([2]f64) = .empty,
    /// anchor chunks of the last step (deduplicated)
    anchor_chunks: std.ArrayList([2]i32) = .empty,
    scratch: std.ArrayList(u32) = .empty,
    dist: std.ArrayList(f64) = .empty,
    cell: f64 = 128,
    chunk: f64 = 512,
    radius: i32 = 2,
    live: usize = 0,

    pub fn deinit(self: *SpaceData) void {
        var it = self.buckets.valueIterator();
        while (it.next()) |l| l.deinit(engine.gpa);
        self.buckets.deinit(engine.gpa);
        self.entries.deinit(engine.gpa);
        self.free.deinit(engine.gpa);
        self.by_id.deinit(engine.gpa);
        self.anchors.deinit(engine.gpa);
        self.always_draw.deinit(engine.gpa);
        self.points.deinit(engine.gpa);
        self.anchor_chunks.deinit(engine.gpa);
        self.scratch.deinit(engine.gpa);
        self.dist.deinit(engine.gpa);
    }

    fn key(cx: i32, cy: i32) u64 {
        return (@as(u64, @as(u32, @bitCast(cx))) << 32) | @as(u32, @bitCast(cy));
    }

    pub fn cellOf(self: *const SpaceData, v: f64) i32 {
        return floorDiv(v, self.cell);
    }

    pub fn chunkOf(self: *const SpaceData, v: f64) i32 {
        return floorDiv(v, self.chunk);
    }

    fn floorDiv(v: f64, size: f64) i32 {
        const q = @floor(v / size);
        if (!(q == q)) return 0; // NaN
        return @intFromFloat(std.math.clamp(q, -1.0e9, 1.0e9));
    }

    fn bucketAdd(self: *SpaceData, slot: u32) !void {
        const e = &self.entries.items[slot];
        const gop = try self.buckets.getOrPut(engine.gpa, key(e.bx, e.by));
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(engine.gpa, slot);
    }

    fn bucketRemove(self: *SpaceData, slot: u32) void {
        const e = &self.entries.items[slot];
        if (self.buckets.getPtr(key(e.bx, e.by))) |list| {
            for (list.items, 0..) |v, i| if (v == slot) {
                _ = list.swapRemove(i);
                break;
            };
        }
    }

    fn listRemove(list: *std.ArrayList(u32), slot: u32) void {
        for (list.items, 0..) |v, i| if (v == slot) {
            _ = list.orderedRemove(i);
            return;
        };
    }

    /// Insert or update an entry; returns its slot.
    pub fn put(self: *SpaceData, id: i64, x: f64, y: f64, flags: u8, asleep: bool) !u32 {
        if (self.by_id.get(id)) |slot| {
            const e = &self.entries.items[slot];
            if (e.flags != flags) {
                if ((e.flags & flag_anchor) != 0) listRemove(&self.anchors, slot);
                if ((e.flags & flag_draw) != 0) listRemove(&self.always_draw, slot);
                if ((flags & flag_anchor) != 0) try self.anchors.append(engine.gpa, slot);
                if ((flags & flag_draw) != 0) try self.always_draw.append(engine.gpa, slot);
                e.flags = flags;
            }
            self.move(slot, x, y) catch {};
            return slot;
        }
        const slot: u32 = if (self.free.pop()) |s| s else blk: {
            try self.entries.append(engine.gpa, undefined);
            break :blk @intCast(self.entries.items.len - 1);
        };
        self.entries.items[slot] = .{
            .id = id,
            .x = x,
            .y = y,
            .bx = self.cellOf(x),
            .by = self.cellOf(y),
            .flags = flags,
            .asleep = asleep,
            .alive = true,
        };
        try self.bucketAdd(slot);
        try self.by_id.put(engine.gpa, id, slot);
        if ((flags & flag_anchor) != 0) try self.anchors.append(engine.gpa, slot);
        if ((flags & flag_draw) != 0) try self.always_draw.append(engine.gpa, slot);
        self.live += 1;
        return slot;
    }

    pub fn move(self: *SpaceData, slot: u32, x: f64, y: f64) !void {
        const e = &self.entries.items[slot];
        e.x = x;
        e.y = y;
        const bx = self.cellOf(x);
        const by = self.cellOf(y);
        if (bx == e.bx and by == e.by) return;
        self.bucketRemove(slot);
        e.bx = bx;
        e.by = by;
        try self.bucketAdd(slot);
    }

    pub fn remove(self: *SpaceData, id: i64) bool {
        const slot = self.by_id.get(id) orelse return false;
        const e = &self.entries.items[slot];
        self.bucketRemove(slot);
        if ((e.flags & flag_anchor) != 0) listRemove(&self.anchors, slot);
        if ((e.flags & flag_draw) != 0) listRemove(&self.always_draw, slot);
        e.alive = false;
        _ = self.by_id.remove(id);
        self.free.append(engine.gpa, slot) catch {};
        self.live -= 1;
        return true;
    }

    pub fn clear(self: *SpaceData) void {
        var it = self.buckets.valueIterator();
        while (it.next()) |l| l.deinit(engine.gpa);
        self.buckets.clearRetainingCapacity();
        self.entries.clearRetainingCapacity();
        self.free.clearRetainingCapacity();
        self.by_id.clearRetainingCapacity();
        self.anchors.clearRetainingCapacity();
        self.always_draw.clearRetainingCapacity();
        self.anchor_chunks.clearRetainingCapacity();
        self.live = 0;
    }

    /// Recompute the chunks that anchors stand in (entities flagged anchor + points).
    pub fn computeAnchors(self: *SpaceData) !void {
        self.anchor_chunks.clearRetainingCapacity();
        for (self.anchors.items) |slot| {
            const e = self.entries.items[slot];
            try self.addAnchorChunk(self.chunkOf(e.x), self.chunkOf(e.y));
        }
        for (self.points.items) |p| try self.addAnchorChunk(self.chunkOf(p[0]), self.chunkOf(p[1]));
    }

    fn addAnchorChunk(self: *SpaceData, cx: i32, cy: i32) !void {
        for (self.anchor_chunks.items) |a| if (a[0] == cx and a[1] == cy) return;
        try self.anchor_chunks.append(engine.gpa, .{ cx, cy });
    }

    /// Whether a chunk is awake (no anchors at all = everything awake).
    pub fn chunkActive(self: *const SpaceData, cx: i32, cy: i32) bool {
        if (self.anchor_chunks.items.len == 0) return true;
        for (self.anchor_chunks.items) |a| {
            if (@abs(cx - a[0]) <= self.radius and @abs(cy - a[1]) <= self.radius) return true;
        }
        return false;
    }

    pub fn entryActive(self: *const SpaceData, e: Entry) bool {
        if ((e.flags & flag_always) != 0) return true;
        return self.chunkActive(self.chunkOf(e.x), self.chunkOf(e.y));
    }

    fn lessById(self: *const SpaceData, a: u32, b: u32) bool {
        return self.entries.items[a].id < self.entries.items[b].id;
    }

    pub fn sortById(self: *SpaceData, list: []u32) void {
        std.mem.sort(u32, list, self, struct {
            fn f(s: *const SpaceData, a: u32, b: u32) bool {
                return s.lessById(a, b);
            }
        }.f);
    }

    /// Slots of entries whose position is inside the rectangle [x, x+w) x [y, y+h), into scratch.
    pub fn gatherRect(self: *SpaceData, x: f64, y: f64, w: f64, h: f64) !void {
        self.scratch.clearRetainingCapacity();
        const x0 = self.cellOf(x);
        const y0 = self.cellOf(y);
        const x1 = self.cellOf(x + w);
        const y1 = self.cellOf(y + h);
        // a huge rectangle: walk the buckets instead of the cells
        const cells: i64 = (@as(i64, x1) - x0 + 1) * (@as(i64, y1) - y0 + 1);
        if (cells > @as(i64, @intCast(self.buckets.count())) * 2 + 16) {
            var it = self.buckets.iterator();
            while (it.next()) |kv| {
                for (kv.value_ptr.items) |slot| {
                    const e = self.entries.items[slot];
                    if (e.x >= x and e.x < x + w and e.y >= y and e.y < y + h) try self.scratch.append(engine.gpa, slot);
                }
            }
            return;
        }
        var cy = y0;
        while (cy <= y1) : (cy += 1) {
            var cx = x0;
            while (cx <= x1) : (cx += 1) {
                const list = self.buckets.getPtr(key(cx, cy)) orelse continue;
                for (list.items) |slot| {
                    const e = self.entries.items[slot];
                    if (e.x >= x and e.x < x + w and e.y >= y and e.y < y + h) try self.scratch.append(engine.gpa, slot);
                }
            }
        }
    }
};

// ================================================================ Lua type
pub const Space = struct {
    pub const lua_meta = "moon.Space";
    data: *SpaceData,

    pub const lua_methods = .{
        .add = add,
        .update = update,
        .remove = remove,
        .has = has,
        .sync = sync,
        .step = step,
        .rect = rect,
        .circle = circle,
        .set_points = setPoints,
        .is_active = isActive,
        .chunk_of = chunkOfLua,
        .active_chunks = activeChunks,
        .pos = pos,
        .count = count,
        .clear = clear,
        .config = config,
        .signature = signature,
    };
    pub const lua_docs = .{
        .add = .{ "e: table", "", "Index an entity table (reads id, x, y, always_active, anchor, draw_always, slept). Adding an id again updates it." },
        .update = .{ "e: table", "", "Re-read an entity's position (and flags) after a teleport." },
        .remove = .{ "id: integer", "boolean", "Forget an entity; false when it was not indexed." },
        .has = .{ "id: integer", "boolean", "The id is indexed." },
        .sync = .{ "list: table, n?: integer", "", "Re-read the positions of entities list[1..n] (default #list) in one call." },
        .step = .{ "active: table, woke: table, slept: table", "integer, integer, integer", "Decide which entities are awake. Fills `active` with the awake entities (by id), `woke` with those that just woke and `slept` with those that just fell asleep; returns the three counts. Entries past each count are set to nil." },
        .rect = .{ "x: number, y: number, w: number, h: number, out: table, always?: boolean", "integer", "Entities whose position is inside the rectangle, by id, into `out` (rest cleared); always = true also includes draw_always entities. Returns the count." },
        .circle = .{ "x: number, y: number, r: number, out: table", "integer", "Entities within distance r, nearest first (ties by id), into `out`. Returns the count." },
        .set_points = .{ "points: number[]", "", "Extra anchor positions {x1, y1, x2, y2, ...} (cameras). Takes effect at the next step." },
        .is_active = .{ "x: number, y: number", "boolean", "Whether the chunk containing this position was awake at the last step." },
        .chunk_of = .{ "x: number, y: number", "integer, integer", "Chunk coordinates of a position." },
        .active_chunks = .{ "", "integer[]", "Awake chunks as {cx1, cy1, cx2, cy2, ...} (empty when there are no anchors, meaning everything is awake)." },
        .pos = .{ "id: integer", "number?, number?", "Indexed position of an entity." },
        .count = .{ "", "integer", "Number of indexed entities." },
        .clear = .{ "", "", "Forget every entity." },
        .config = .{ "", "number, number, integer", "cell size, chunk size, active radius (chunks)." },
        .signature = .{ "", "integer", "Hash of the anchor chunks of the last step: changes exactly when the set of awake chunks changes." },
    };

    fn readEntry(l: *c.State, idx: c_int) !struct { id: i64, x: f64, y: f64, flags: u8, slept: bool } {
        if (c.lua_type(l, idx) != c.TTABLE) return bind.fail("expected an entity table, got {s}", .{bind.typeName(l, idx)});
        _ = c.lua_getfield(l, idx, "id");
        var ok: c_int = 0;
        const id = c.lua_tointegerx(l, -1, &ok);
        c.lua_pop(l, 1);
        if (ok == 0) return bind.fail("entity has no integer id", .{});
        const x = bind.fieldNum(l, idx, "x", 0);
        const y = bind.fieldNum(l, idx, "y", 0);
        var flags: u8 = 0;
        if (bind.fieldBool(l, idx, "always_active", false)) flags |= flag_always;
        if (bind.fieldBool(l, idx, "anchor", false)) flags |= flag_anchor;
        if (bind.fieldBool(l, idx, "draw_always", false)) flags |= flag_draw;
        _ = c.lua_getfield(l, idx, "slept");
        const slept = c.lua_type(l, -1) != c.TNIL;
        c.lua_pop(l, 1);
        return .{ .id = id, .x = x, .y = y, .flags = flags, .slept = slept };
    }

    fn add(l: *c.State, self: *Space, e: bind.Table) !void {
        const r = try readEntry(l, e.idx);
        _ = try self.data.put(r.id, r.x, r.y, r.flags, r.slept);
        _ = c.lua_getiuservalue(l, 1, 1);
        c.lua_pushvalue(l, e.idx);
        c.lua_rawseti(l, -2, r.id);
        c.lua_pop(l, 1);
    }
    fn update(l: *c.State, self: *Space, e: bind.Table) !void {
        const r = try readEntry(l, e.idx);
        const slot = self.data.by_id.get(r.id) orelse return;
        const en = self.data.entries.items[slot];
        _ = try self.data.put(r.id, r.x, r.y, r.flags, en.asleep);
    }
    fn remove(l: *c.State, self: *Space, id: i64) bool {
        if (!self.data.remove(id)) return false;
        _ = c.lua_getiuservalue(l, 1, 1);
        c.lua_pushnil(l);
        c.lua_rawseti(l, -2, id);
        c.lua_pop(l, 1);
        return true;
    }
    fn has(self: *Space, id: i64) bool {
        return self.data.by_id.contains(id);
    }
    fn sync(l: *c.State, self: *Space, list: bind.Table, n: ?i64) !void {
        const count_n: i64 = n orelse @intCast(c.lua_rawlen(l, list.idx));
        var i: i64 = 1;
        while (i <= count_n) : (i += 1) {
            _ = c.lua_rawgeti(l, list.idx, i);
            if (c.lua_type(l, -1) == c.TTABLE) {
                const t = c.lua_gettop(l);
                _ = c.lua_getfield(l, t, "id");
                const id = c.lua_tointegerx(l, -1, null);
                c.lua_pop(l, 1);
                if (self.data.by_id.get(id)) |slot| {
                    try self.data.move(slot, bind.fieldNum(l, t, "x", 0), bind.fieldNum(l, t, "y", 0));
                }
            }
            c.lua_pop(l, 1);
        }
    }

    /// Write entity tables of `slots` into the table at `out` (1..n) and clear what follows.
    fn fill(l: *c.State, self: *Space, out: c_int, slots: []const u32) void {
        _ = c.lua_getiuservalue(l, 1, 1);
        const uv = c.lua_gettop(l);
        for (slots, 0..) |slot, k| {
            _ = c.lua_rawgeti(l, uv, self.data.entries.items[slot].id);
            c.lua_rawseti(l, out, @intCast(k + 1));
        }
        var k: i64 = @intCast(slots.len + 1);
        const old: i64 = @intCast(c.lua_rawlen(l, out));
        while (k <= old) : (k += 1) {
            c.lua_pushnil(l);
            c.lua_rawseti(l, out, k);
        }
        c.lua_pop(l, 1);
    }

    fn step(l: *c.State, self: *Space, active: bind.Table, woke: bind.Table, slept: bind.Table) !struct { usize, usize, usize } {
        const d = self.data;
        try d.computeAnchors();
        var act: std.ArrayList(u32) = .empty;
        defer act.deinit(engine.gpa);
        var wk: std.ArrayList(u32) = .empty;
        defer wk.deinit(engine.gpa);
        var sl: std.ArrayList(u32) = .empty;
        defer sl.deinit(engine.gpa);
        try act.ensureTotalCapacity(engine.gpa, d.live);
        for (d.entries.items, 0..) |*e, i| {
            if (!e.alive) continue;
            const slot: u32 = @intCast(i);
            const on = d.entryActive(e.*);
            if (on) {
                try act.append(engine.gpa, slot);
                if (e.asleep) {
                    e.asleep = false;
                    try wk.append(engine.gpa, slot);
                }
            } else if (!e.asleep) {
                e.asleep = true;
                try sl.append(engine.gpa, slot);
            }
        }
        d.sortById(act.items);
        d.sortById(wk.items);
        d.sortById(sl.items);
        fill(l, self, active.idx, act.items);
        fill(l, self, woke.idx, wk.items);
        fill(l, self, slept.idx, sl.items);
        return .{ act.items.len, wk.items.len, sl.items.len };
    }

    fn rect(l: *c.State, self: *Space, x: f64, y: f64, w: f64, h: f64, out: bind.Table, always: ?bool) !usize {
        const d = self.data;
        try d.gatherRect(x, y, w, h);
        if (always orelse false) {
            for (d.always_draw.items) |slot| {
                const e = d.entries.items[slot];
                const inside = e.x >= x and e.x < x + w and e.y >= y and e.y < y + h;
                if (!inside) try d.scratch.append(engine.gpa, slot);
            }
        }
        d.sortById(d.scratch.items);
        fill(l, self, out.idx, d.scratch.items);
        return d.scratch.items.len;
    }

    fn circle(l: *c.State, self: *Space, x: f64, y: f64, r: f64, out: bind.Table) !usize {
        const d = self.data;
        try d.gatherRect(x - r, y - r, r * 2, r * 2);
        // keep those within r; sort by (distance, id)
        var j: usize = 0;
        d.dist.clearRetainingCapacity();
        for (d.scratch.items) |slot| {
            const e = d.entries.items[slot];
            const dx = e.x - x;
            const dy = e.y - y;
            const d2 = dx * dx + dy * dy;
            if (d2 <= r * r) {
                d.scratch.items[j] = slot;
                j += 1;
                try d.dist.append(engine.gpa, d2);
            }
        }
        d.scratch.shrinkRetainingCapacity(j);
        // sort an index permutation by (dist, id)
        const Ctx = struct {
            s: *const SpaceData,
            fn less(ctx: @This(), a: usize, b: usize) bool {
                const da = ctx.s.dist.items[a];
                const db = ctx.s.dist.items[b];
                if (da != db) return da < db;
                return ctx.s.entries.items[ctx.s.scratch.items[a]].id < ctx.s.entries.items[ctx.s.scratch.items[b]].id;
            }
        };
        var perm = try engine.gpa.alloc(usize, j);
        defer engine.gpa.free(perm);
        for (0..j) |k| perm[k] = k;
        std.mem.sort(usize, perm, Ctx{ .s = d }, Ctx.less);
        var sorted = try engine.gpa.alloc(u32, j);
        defer engine.gpa.free(sorted);
        for (perm, 0..) |p, k| sorted[k] = d.scratch.items[p];
        fill(l, self, out.idx, sorted);
        return j;
    }

    fn setPoints(l: *c.State, self: *Space, pts: bind.Table) !void {
        const d = self.data;
        d.points.clearRetainingCapacity();
        const n: usize = @intCast(c.lua_rawlen(l, pts.idx));
        var i: usize = 1;
        while (i + 1 <= n) : (i += 2) {
            _ = c.lua_rawgeti(l, pts.idx, @intCast(i));
            const x = c.lua_tonumberx(l, -1, null);
            _ = c.lua_rawgeti(l, pts.idx, @intCast(i + 1));
            const y = c.lua_tonumberx(l, -1, null);
            c.lua_pop(l, 2);
            try d.points.append(engine.gpa, .{ x, y });
        }
    }
    fn isActive(self: *Space, x: f64, y: f64) bool {
        return self.data.chunkActive(self.data.chunkOf(x), self.data.chunkOf(y));
    }
    fn chunkOfLua(self: *Space, x: f64, y: f64) struct { i32, i32 } {
        return .{ self.data.chunkOf(x), self.data.chunkOf(y) };
    }
    fn activeChunks(l: *c.State, self: *Space) !bind.Pushed {
        const d = self.data;
        var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
        defer seen.deinit(engine.gpa);
        var list: std.ArrayList([2]i32) = .empty;
        defer list.deinit(engine.gpa);
        for (d.anchor_chunks.items) |a| {
            var cy = a[1] - d.radius;
            while (cy <= a[1] + d.radius) : (cy += 1) {
                var cx = a[0] - d.radius;
                while (cx <= a[0] + d.radius) : (cx += 1) {
                    const gop = try seen.getOrPut(engine.gpa, SpaceData.key(cx, cy));
                    if (!gop.found_existing) try list.append(engine.gpa, .{ cx, cy });
                }
            }
        }
        std.mem.sort([2]i32, list.items, {}, struct {
            fn f(_: void, a: [2]i32, b: [2]i32) bool {
                if (a[1] != b[1]) return a[1] < b[1];
                return a[0] < b[0];
            }
        }.f);
        c.lua_createtable(l, @intCast(list.items.len * 2), 0);
        for (list.items, 0..) |p, k| {
            c.lua_pushinteger(l, p[0]);
            c.lua_rawseti(l, -2, @intCast(k * 2 + 1));
            c.lua_pushinteger(l, p[1]);
            c.lua_rawseti(l, -2, @intCast(k * 2 + 2));
        }
        return .{ .n = 1 };
    }
    fn pos(self: *Space, id: i64) struct { ?f64, ?f64 } {
        const slot = self.data.by_id.get(id) orelse return .{ null, null };
        const e = self.data.entries.items[slot];
        return .{ e.x, e.y };
    }
    fn count(self: *Space) usize {
        return self.data.live;
    }
    fn clear(l: *c.State, self: *Space) void {
        self.data.clear();
        c.lua_newtable(l);
        _ = c.lua_setiuservalue(l, 1, 1);
    }
    fn signature(self: *Space) i64 {
        var h = std.hash.Wyhash.init(0x73706163);
        const d = self.data;
        h.update(std.mem.asBytes(&d.radius));
        const n: u64 = d.anchor_chunks.items.len;
        h.update(std.mem.asBytes(&n));
        for (d.anchor_chunks.items) |a| h.update(std.mem.asBytes(&a));
        return @bitCast(h.final());
    }
    fn config(self: *Space) struct { f64, f64, i32 } {
        return .{ self.data.cell, self.data.chunk, self.data.radius };
    }

    pub fn luaGc(self: *Space) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ module API
pub const lua_api = .{
    .new = newSpace,
};

pub const lua_docs = .{
    .new = .{ "opts?: {cell?: number, chunk?: number, radius?: integer}", "moon.Space", "Create a spatial index: query buckets of `cell` pixels (default 128), activity chunks of `chunk` pixels (default 512) and an active radius in chunks (default 2)." },
};

const SpaceOpts = struct { cell: f64 = 128, chunk: f64 = 512, radius: i32 = 2 };

fn newSpace(l: *c.State, opts: ?SpaceOpts) !bind.Pushed {
    const o = opts orelse SpaceOpts{};
    const d = try engine.gpa.create(SpaceData);
    d.* = .{ .cell = @max(4, o.cell), .chunk = @max(16, o.chunk), .radius = @max(0, o.radius) };
    _ = bind.pushUser(l, Space, .{ .data = d });
    c.lua_newtable(l);
    _ = c.lua_setiuservalue(l, -2, 1);
    return .{ .n = 1 };
}

// ================================================================ tests
test "space buckets, rect and activity" {
    const d = try engine.gpa.create(SpaceData);
    d.* = .{ .cell = 32, .chunk = 100, .radius = 1 };
    defer {
        d.deinit();
        engine.gpa.destroy(d);
    }
    _ = try d.put(1, 10, 10, 0, false);
    _ = try d.put(2, 50, 10, 0, false);
    _ = try d.put(3, 1000, 1000, 0, false);
    _ = try d.put(4, 5, 5, flag_anchor, false);
    try d.gatherRect(0, 0, 60, 60);
    d.sortById(d.scratch.items);
    try std.testing.expectEqual(@as(usize, 3), d.scratch.items.len);
    try d.computeAnchors();
    try std.testing.expect(d.entryActive(d.entries.items[0]));
    try std.testing.expect(!d.entryActive(d.entries.items[2]));
    // move the far one next to the anchor
    try d.move(2, 120, 120);
    try std.testing.expect(d.entryActive(d.entries.items[2]));
    try std.testing.expect(d.remove(1));
    try std.testing.expect(!d.remove(1));
    try std.testing.expectEqual(@as(usize, 3), d.live);
    // slot reuse
    const s = try d.put(9, 0, 0, 0, false);
    try std.testing.expectEqual(@as(u32, 0), s);
}
