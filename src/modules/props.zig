//! moon.props — tens of thousands of static world objects (trees, grass, rocks, bushes) stored
//! natively instead of as Lua entities.
//!
//! A prop is a small record: kind, position (feet), variant, stage, hp, an integer `data` and a
//! `due` tick. Kinds are registered from Lua with their image frames, optional solid body and
//! default hp. Props live in chunks; drawing collects the props inside a view, sorts them by y
//! and draws them natively, interleaved with entities (draw_until / draw_rest). Solid props get
//! moon.physics bodies only while their chunk is active (activate). `take_due` hands out props
//! whose timer ran out (regrowth, spoiling), independent of chunks. save/load/hash use a compact,
//! explicit little-endian encoding, so saves and hashes are identical on every platform.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const gfx = @import("gfx.zig");
const physics = @import("physics.zig");

pub const lua_name = "props";
pub const lua_types = .{Props};

const max_kinds = 4096;
const save_magic = "MPRP";
const save_version: u32 = 1;

pub const Frame = struct { x: f32, y: f32, w: f32, h: f32, ox: f32, oy: f32 };

pub const Kind = struct {
    defined: bool = false,
    slot: ?u32 = null,
    frames: std.ArrayList(Frame) = .empty,
    variants: u16 = 1,
    color: rl.Color = rl.Color.white,
    scale: f32 = 1,
    solid: bool = false,
    bw: f32 = 0,
    bh: f32 = 0,
    box: f32 = 0,
    boy: f32 = 0,
    layer: u32 = 1,
    hp: i16 = 1,
};

pub const Prop = struct {
    kind: u16 = 0,
    variant: u8 = 0,
    stage: u8 = 0,
    hp: i16 = 0,
    gen: u8 = 0,
    alive: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    data: i32 = 0,
    due: i64 = 0,
    body: u32 = 0, // physics body index + 1 while registered
    cx: i32 = 0,
    cy: i32 = 0,
};

const DueEntry = struct { due: i64, slot: u32, gen: u8 };

pub const PropsData = struct {
    kinds: std.ArrayList(Kind) = .empty,
    props: std.ArrayList(Prop) = .empty,
    free: std.ArrayList(u32) = .empty,
    chunks: std.AutoHashMapUnmanaged(u64, std.ArrayList(u32)) = .empty,
    active: std.AutoHashMapUnmanaged(u64, void) = .empty,
    heap: std.ArrayList(DueEntry) = .empty,
    body_to_slot: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    visible: std.ArrayList(u32) = .empty,
    cursor: usize = 0,
    scratch: std.ArrayList(u32) = .empty,
    dist: std.ArrayList(f32) = .empty,
    chunk: f32 = 512,
    live: usize = 0,
    phys: ?*physics.WorldData = null,
    drawn: usize = 0,
    /// activate_all was used: every prop gets a body, wherever it is
    all_active: bool = false,

    /// Frees everything but leaves physics bodies alone: when Lua collects a Props and its physics
    /// world in the same cycle, the world may already be gone (call clear() to drop bodies early).
    pub fn deinit(self: *PropsData) void {
        for (self.kinds.items) |*k| {
            k.frames.deinit(engine.gpa);
            if (k.slot) |s| gfx.releaseTexture(s);
        }
        self.kinds.deinit(engine.gpa);
        self.props.deinit(engine.gpa);
        self.free.deinit(engine.gpa);
        var it = self.chunks.valueIterator();
        while (it.next()) |l| l.deinit(engine.gpa);
        self.chunks.deinit(engine.gpa);
        self.active.deinit(engine.gpa);
        self.heap.deinit(engine.gpa);
        self.body_to_slot.deinit(engine.gpa);
        self.visible.deinit(engine.gpa);
        self.scratch.deinit(engine.gpa);
        self.dist.deinit(engine.gpa);
    }

    fn key(cx: i32, cy: i32) u64 {
        return (@as(u64, @as(u32, @bitCast(cx))) << 32) | @as(u32, @bitCast(cy));
    }

    fn chunkOf(self: *const PropsData, v: f32) i32 {
        const q = @floor(v / self.chunk);
        if (!(q == q)) return 0;
        return @intFromFloat(std.math.clamp(q, -1.0e9, 1.0e9));
    }

    pub fn idOf(self: *const PropsData, slot: u32) i64 {
        return @as(i64, slot + 1) | (@as(i64, self.props.items[slot].gen) << 24);
    }

    pub fn slotOf(self: *const PropsData, id: i64) ?u32 {
        if (id <= 0) return null;
        const i = id & 0xFFFFFF;
        const gen: i64 = (id >> 24) & 0xFF;
        if (i < 1 or i > self.props.items.len) return null;
        const p = self.props.items[@intCast(i - 1)];
        if (!p.alive or p.gen != gen) return null;
        return @intCast(i - 1);
    }

    pub fn kind(self: *PropsData, k: u16) ?*Kind {
        if (k >= self.kinds.items.len) return null;
        const kd = &self.kinds.items[k];
        return if (kd.defined) kd else null;
    }

    fn chunkAdd(self: *PropsData, slot: u32) !void {
        const p = &self.props.items[slot];
        const gop = try self.chunks.getOrPut(engine.gpa, key(p.cx, p.cy));
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        try gop.value_ptr.append(engine.gpa, slot);
    }

    fn chunkRemove(self: *PropsData, slot: u32) void {
        const p = &self.props.items[slot];
        if (self.chunks.getPtr(key(p.cx, p.cy))) |list| {
            for (list.items, 0..) |v, i| if (v == slot) {
                _ = list.swapRemove(i);
                break;
            };
        }
    }

    pub fn add(self: *PropsData, k: u16, x: f32, y: f32, variant: u8, stage: u8, hp: ?i16, data: i32) !u32 {
        const kd = self.kind(k) orelse return error.UnknownKind;
        const slot: u32 = if (self.free.pop()) |s| s else blk: {
            try self.props.append(engine.gpa, .{});
            break :blk @intCast(self.props.items.len - 1);
        };
        const gen = self.props.items[slot].gen +% 1;
        self.props.items[slot] = .{
            .kind = k,
            .variant = variant,
            .stage = stage,
            .hp = hp orelse kd.hp,
            .gen = gen,
            .alive = true,
            .x = x,
            .y = y,
            .data = data,
            .cx = self.chunkOf(x),
            .cy = self.chunkOf(y),
        };
        try self.chunkAdd(slot);
        self.live += 1;
        if (self.all_active or self.active.contains(key(self.props.items[slot].cx, self.props.items[slot].cy))) try self.attachBody(slot);
        return slot;
    }

    pub fn remove(self: *PropsData, slot: u32) void {
        self.detachBody(slot);
        self.chunkRemove(slot);
        self.props.items[slot].alive = false;
        self.free.append(engine.gpa, slot) catch {};
        self.live -= 1;
    }

    pub fn moveTo(self: *PropsData, slot: u32, x: f32, y: f32) !void {
        const p = &self.props.items[slot];
        p.x = x;
        p.y = y;
        const cx = self.chunkOf(x);
        const cy = self.chunkOf(y);
        const had_body = p.body != 0;
        if (had_body) self.detachBody(slot);
        if (cx != p.cx or cy != p.cy) {
            self.chunkRemove(slot);
            p.cx = cx;
            p.cy = cy;
            try self.chunkAdd(slot);
        }
        if (self.all_active or self.active.contains(key(cx, cy))) try self.attachBody(slot);
    }

    // ---------------------------------------------------------------- physics bodies
    fn attachBody(self: *PropsData, slot: u32) !void {
        const ph = self.phys orelse return;
        const p = &self.props.items[slot];
        if (p.body != 0) return;
        const kd = self.kind(p.kind) orelse return;
        if (!kd.solid or kd.bw <= 0 or kd.bh <= 0) return;
        const idx = try ph.add(.{ .x = p.x + kd.box, .y = p.y + kd.boy, .w = kd.bw, .h = kd.bh, .kind = .solid, .layer = kd.layer });
        p.body = idx + 1;
        try self.body_to_slot.put(engine.gpa, idx, slot);
    }

    fn detachBody(self: *PropsData, slot: u32) void {
        const p = &self.props.items[slot];
        if (p.body == 0) return;
        if (self.phys) |ph| {
            ph.remove(p.body - 1);
            _ = self.body_to_slot.remove(p.body - 1);
        }
        p.body = 0;
    }

    fn unbindBodies(self: *PropsData) void {
        for (self.props.items, 0..) |p, i| {
            if (p.alive and p.body != 0) self.detachBody(@intCast(i));
        }
        self.active.clearRetainingCapacity();
    }

    /// Make exactly these chunks active (bodies registered for their solid props).
    pub fn activate(self: *PropsData, chunks: []const [2]i32) !void {
        self.all_active = false;
        var next: std.AutoHashMapUnmanaged(u64, void) = .empty;
        errdefer next.deinit(engine.gpa);
        for (chunks) |ch| try next.put(engine.gpa, key(ch[0], ch[1]), {});
        // deactivate chunks that are no longer wanted
        var it = self.active.keyIterator();
        while (it.next()) |k| {
            if (next.contains(k.*)) continue;
            if (self.chunks.getPtr(k.*)) |list| for (list.items) |slot| self.detachBody(slot);
        }
        // activate new ones
        var it2 = next.keyIterator();
        while (it2.next()) |k| {
            if (self.active.contains(k.*)) continue;
            if (self.chunks.getPtr(k.*)) |list| for (list.items) |slot| try self.attachBody(slot);
        }
        self.active.deinit(engine.gpa);
        self.active = next;
    }

    // ---------------------------------------------------------------- timers
    fn heapLess(a: DueEntry, b: DueEntry) bool {
        if (a.due != b.due) return a.due < b.due;
        return a.slot < b.slot;
    }

    fn heapPush(self: *PropsData, e: DueEntry) !void {
        try self.heap.append(engine.gpa, e);
        var i = self.heap.items.len - 1;
        while (i > 0) {
            const parent = (i - 1) / 2;
            if (!heapLess(self.heap.items[i], self.heap.items[parent])) break;
            std.mem.swap(DueEntry, &self.heap.items[i], &self.heap.items[parent]);
            i = parent;
        }
    }

    fn heapPop(self: *PropsData) ?DueEntry {
        const items = self.heap.items;
        if (items.len == 0) return null;
        const top = items[0];
        const last = self.heap.pop().?;
        if (self.heap.items.len > 0) {
            self.heap.items[0] = last;
            var i: usize = 0;
            const n = self.heap.items.len;
            while (true) {
                const l = i * 2 + 1;
                const r = l + 1;
                var m = i;
                if (l < n and heapLess(self.heap.items[l], self.heap.items[m])) m = l;
                if (r < n and heapLess(self.heap.items[r], self.heap.items[m])) m = r;
                if (m == i) break;
                std.mem.swap(DueEntry, &self.heap.items[i], &self.heap.items[m]);
                i = m;
            }
        }
        return top;
    }

    pub fn setDue(self: *PropsData, slot: u32, due: i64) !void {
        const p = &self.props.items[slot];
        p.due = due;
        if (due > 0) try self.heapPush(.{ .due = due, .slot = slot, .gen = p.gen });
    }

    fn rebuildHeap(self: *PropsData) !void {
        self.heap.clearRetainingCapacity();
        for (self.props.items, 0..) |p, i| {
            if (p.alive and p.due > 0) try self.heapPush(.{ .due = p.due, .slot = @intCast(i), .gen = p.gen });
        }
    }

    // ---------------------------------------------------------------- queries
    fn gather(self: *PropsData, x: f32, y: f32, w: f32, h: f32, kind_filter: ?u16) !void {
        self.scratch.clearRetainingCapacity();
        const x0 = self.chunkOf(x);
        const y0 = self.chunkOf(y);
        const x1 = self.chunkOf(x + w);
        const y1 = self.chunkOf(y + h);
        // a huge rectangle (everything): walk the chunks that exist instead of every coordinate
        const span: i64 = (@as(i64, x1) - x0 + 1) * (@as(i64, y1) - y0 + 1);
        if (span > @as(i64, @intCast(self.chunks.count())) * 2 + 16) {
            var it = self.chunks.iterator();
            while (it.next()) |kv| {
                for (kv.value_ptr.items) |slot| {
                    const p = self.props.items[slot];
                    if (kind_filter) |kf| if (p.kind != kf) continue;
                    if (p.x >= x and p.x < x + w and p.y >= y and p.y < y + h) try self.scratch.append(engine.gpa, slot);
                }
            }
            // chunk iteration order is the hash map's: sort for a stable result
            std.mem.sort(u32, self.scratch.items, {}, std.sort.asc(u32));
            return;
        }
        var cy = y0;
        while (cy <= y1) : (cy += 1) {
            var cx = x0;
            while (cx <= x1) : (cx += 1) {
                const list = self.chunks.getPtr(key(cx, cy)) orelse continue;
                for (list.items) |slot| {
                    const p = self.props.items[slot];
                    if (kind_filter) |kf| if (p.kind != kf) continue;
                    if (p.x >= x and p.x < x + w and p.y >= y and p.y < y + h) try self.scratch.append(engine.gpa, slot);
                }
            }
        }
    }

    fn sortSlots(self: *PropsData, list: []u32) void {
        std.mem.sort(u32, list, self, struct {
            fn f(s: *const PropsData, a: u32, b: u32) bool {
                return s.idOf(a) < s.idOf(b);
            }
        }.f);
    }

    // ---------------------------------------------------------------- drawing
    pub fn beginDraw(self: *PropsData, x: f32, y: f32, w: f32, h: f32) !usize {
        // props are anchored at their feet: extend the view down by nothing and up by the sprite
        // height is unknown per kind, so callers pass a margin-extended view
        try self.gather(x, y, w, h, null);
        self.visible.clearRetainingCapacity();
        try self.visible.appendSlice(engine.gpa, self.scratch.items);
        std.mem.sort(u32, self.visible.items, self, struct {
            fn f(s: *const PropsData, a: u32, b: u32) bool {
                const pa = s.props.items[a];
                const pb = s.props.items[b];
                if (pa.y != pb.y) return pa.y < pb.y;
                return s.idOf(a) < s.idOf(b);
            }
        }.f);
        self.cursor = 0;
        self.drawn = 0;
        return self.visible.items.len;
    }

    fn drawOne(self: *PropsData, slot: u32) void {
        const p = self.props.items[slot];
        const kd = self.kind(p.kind) orelse return;
        const tslot = kd.slot orelse return;
        if (kd.frames.items.len == 0) return;
        const variants: usize = @max(1, kd.variants);
        const fi = (@as(usize, p.stage) * variants + (@as(usize, p.variant) % variants)) % kd.frames.items.len;
        const f = kd.frames.items[fi];
        self.drawn += 1;
        if (!engine.canDraw()) return;
        gfx.drawTex(gfx.tex(tslot), .{ .x = f.x, .y = f.y, .width = f.w, .height = f.h }, p.x, p.y, 0, kd.scale, kd.scale, f.ox, f.oy, kd.color);
    }

    pub fn drawUntil(self: *PropsData, y: f32) void {
        while (self.cursor < self.visible.items.len) : (self.cursor += 1) {
            const slot = self.visible.items[self.cursor];
            const p = self.props.items[slot];
            if (!p.alive) continue;
            if (p.y > y) return;
            self.drawOne(slot);
        }
    }

    pub fn drawRest(self: *PropsData) void {
        self.drawUntil(std.math.inf(f32));
    }

    // ---------------------------------------------------------------- persistence
    pub fn encode(self: *PropsData, out: *std.ArrayList(u8)) !void {
        out.clearRetainingCapacity();
        const w = struct {
            fn int(o: *std.ArrayList(u8), comptime T: type, v: T) !void {
                var b: [@sizeOf(T)]u8 = undefined;
                std.mem.writeInt(T, &b, v, .little);
                try o.appendSlice(engine.gpa, &b);
            }
        };
        try out.appendSlice(engine.gpa, save_magic);
        try w.int(out, u32, save_version);
        try w.int(out, u32, @intCast(self.props.items.len));
        for (self.props.items) |p| {
            try w.int(out, u8, @intFromBool(p.alive));
            try w.int(out, u8, p.gen);
            if (!p.alive) continue;
            try w.int(out, u16, p.kind);
            try w.int(out, u8, p.variant);
            try w.int(out, u8, p.stage);
            try w.int(out, i16, p.hp);
            try w.int(out, u32, @bitCast(p.x));
            try w.int(out, u32, @bitCast(p.y));
            try w.int(out, i32, p.data);
            try w.int(out, i64, p.due);
        }
    }

    pub fn decode(self: *PropsData, bytes: []const u8) !void {
        var pos: usize = 0;
        const r = struct {
            fn int(b: []const u8, at: *usize, comptime T: type) !T {
                if (b.len - at.* < @sizeOf(T)) return error.Truncated;
                const v = std.mem.readInt(T, b[at.*..][0..@sizeOf(T)], .little);
                at.* += @sizeOf(T);
                return v;
            }
        };
        if (bytes.len < 12 or !std.mem.eql(u8, bytes[0..4], save_magic)) return error.BadMagic;
        pos = 4;
        const ver = try r.int(bytes, &pos, u32);
        if (ver != save_version) return error.BadVersion;
        const n = try r.int(bytes, &pos, u32);
        // drop everything (bodies first), keep kinds
        self.unbindBodies();
        var it = self.chunks.valueIterator();
        while (it.next()) |l| l.deinit(engine.gpa);
        self.chunks.clearRetainingCapacity();
        self.props.clearRetainingCapacity();
        self.free.clearRetainingCapacity();
        self.body_to_slot.clearRetainingCapacity();
        self.heap.clearRetainingCapacity();
        self.visible.clearRetainingCapacity();
        self.live = 0;
        try self.props.ensureTotalCapacity(engine.gpa, n);
        var i: u32 = 0;
        while (i < n) : (i += 1) {
            const alive = (try r.int(bytes, &pos, u8)) != 0;
            const gen = try r.int(bytes, &pos, u8);
            if (!alive) {
                try self.props.append(engine.gpa, .{ .gen = gen });
                continue;
            }
            var p: Prop = .{ .gen = gen, .alive = true };
            p.kind = try r.int(bytes, &pos, u16);
            p.variant = try r.int(bytes, &pos, u8);
            p.stage = try r.int(bytes, &pos, u8);
            p.hp = try r.int(bytes, &pos, i16);
            p.x = @bitCast(try r.int(bytes, &pos, u32));
            p.y = @bitCast(try r.int(bytes, &pos, u32));
            p.data = try r.int(bytes, &pos, i32);
            p.due = try r.int(bytes, &pos, i64);
            p.cx = self.chunkOf(p.x);
            p.cy = self.chunkOf(p.y);
            try self.props.append(engine.gpa, p);
        }
        // free list in descending order so the lowest slot is reused first (pop from the end)
        var k: usize = self.props.items.len;
        while (k > 0) {
            k -= 1;
            if (!self.props.items[k].alive) try self.free.append(engine.gpa, @intCast(k));
        }
        for (self.props.items, 0..) |p, s| {
            if (!p.alive) continue;
            try self.chunkAdd(@intCast(s));
            self.live += 1;
        }
        try self.rebuildHeap();
    }
};

// ================================================================ Lua type
pub const Props = struct {
    pub const lua_meta = "moon.Props";
    data: *PropsData,

    pub const lua_methods = .{
        .kind = defineKind,
        .add = add,
        .remove = remove,
        .has = has,
        .get = get,
        .set = set,
        .hit = hit,
        .at = at,
        .rect = rect,
        .count = count,
        .bind = bindPhysics,
        .activate = activate,
        .activate_all = activateAll,
        .remap = remap,
        .from_body = fromBody,
        .take_due = takeDue,
        .begin_draw = beginDraw,
        .draw_until = drawUntil,
        .draw_rest = drawRest,
        .drawn = drawnCount,
        .save = save,
        .load = load,
        .hash = hashLua,
        .clear = clear,
        .chunk_of = chunkOfLua,
    };
    pub const lua_docs = .{
        .kind = .{ "kind: integer, def: {image?: moon.Image, frames?: {x: number, y: number, w: number, h: number, ox?: number, oy?: number}[], variants?: integer, color?: color, scale?: number, body?: {w: number, h: number, ox?: number, oy?: number, layer?: integer}, hp?: integer}", "", "Define a prop kind (0..4095). Frames are stage-major: frame = stage * variants + variant (wrapping). Default origin: bottom center. `body` makes the prop solid (registered while its chunk is active)." },
        .add = .{ "kind: integer, x: number, y: number, opts?: {variant?: integer, stage?: integer, hp?: integer, data?: integer, due?: integer}", "integer", "Place a prop with its feet at (x, y); returns its id." },
        .remove = .{ "id: integer", "boolean", "Remove a prop; false when the id is stale." },
        .has = .{ "id: integer", "boolean", "The id refers to a live prop." },
        .get = .{ "id: integer", "{id: integer, kind: integer, x: number, y: number, variant: integer, stage: integer, hp: integer, data: integer, due: integer}?", "A prop's fields, or nil when the id is stale." },
        .set = .{ "id: integer, fields: {x?: number, y?: number, variant?: integer, stage?: integer, hp?: integer, data?: integer, due?: integer, kind?: integer}", "", "Change a prop. `due` (a tick, 0 = none) schedules it for take_due." },
        .hit = .{ "id: integer, amount: integer", "integer", "Subtract hp (not below 0); returns what is left (-1 for a stale id)." },
        .at = .{ "x: number, y: number, r: number, kind?: integer", "integer[]", "Ids of props within r, nearest first (ties by id)." },
        .rect = .{ "x: number, y: number, w: number, h: number, kind?: integer", "integer[]", "Ids of props whose feet are inside the rectangle, by id." },
        .count = .{ "kind?: integer", "integer", "Live props (of one kind)." },
        .bind = .{ "world: moon.World", "", "Use this physics world for solid props (bodies are added by activate)." },
        .activate = .{ "chunks: integer[]", "", "Exactly these chunks {cx1, cy1, ...} have physics bodies for their solid props (pass world.space:active_chunks())." },
        .activate_all = .{ "", "", "Give every solid prop a physics body (worlds without chunks)." },
        .remap = .{ "map: table<integer, integer>", "", "Change kind numbers of existing props (old -> new), e.g. after loading a save made with a different kind list." },
        .from_body = .{ "body: integer", "integer?", "The prop owning a physics body id (from a move hit)." },
        .take_due = .{ "tick: integer", "integer[]", "Props whose due tick is <= tick, earliest first; their due is reset to 0." },
        .begin_draw = .{ "x: number, y: number, w: number, h: number", "integer", "Collect the props inside a view rectangle, sorted by y then id, for draw_until/draw_rest. Returns how many." },
        .draw_until = .{ "y: number", "", "Draw collected props with y <= the given y (interleave with entities sorted by y)." },
        .draw_rest = .{ "", "", "Draw the remaining collected props." },
        .drawn = .{ "", "integer", "Props drawn since the last begin_draw." },
        .save = .{ "", "string", "All props as compact bytes (positions, state, timers; not kinds)." },
        .load = .{ "bytes: string", "", "Replace all props with saved bytes (kinds must be defined already)." },
        .hash = .{ "", "integer", "Stable hash of every prop (same on every platform)." },
        .clear = .{ "", "", "Remove every prop." },
        .chunk_of = .{ "x: number, y: number", "integer, integer", "Chunk coordinates of a position." },
    };

    fn slot(self: *Props, id: i64) !u32 {
        return self.data.slotOf(id) orelse bind.fail("prop {d} does not exist", .{id});
    }

    fn defineKind(l: *c.State, self: *Props, k: i64, def: bind.Table) !void {
        if (k < 0 or k >= max_kinds) return bind.fail("kind must be 0..{d}", .{max_kinds - 1});
        const d = self.data;
        const ku: usize = @intCast(k);
        while (d.kinds.items.len <= ku) try d.kinds.append(engine.gpa, .{});
        var kd = &d.kinds.items[ku];
        kd.frames.clearRetainingCapacity();
        if (kd.slot) |s| gfx.releaseTexture(s);
        kd.slot = null;
        const t = def.idx;
        _ = c.lua_getfield(l, t, "image");
        if (bind.testUser(l, gfx.Image, -1)) |img| {
            gfx.retainTexture(img.slot);
            kd.slot = img.slot;
        } else if (c.lua_type(l, -1) != c.TNIL) {
            c.lua_pop(l, 1);
            return bind.fail("kind {d}: image must be a moon.Image", .{k});
        }
        c.lua_pop(l, 1);
        kd.variants = @intFromFloat(std.math.clamp(@floor(bind.fieldNum(l, t, "variants", 1)), 1, 255));
        kd.scale = @floatCast(bind.fieldNum(l, t, "scale", 1));
        kd.hp = @intFromFloat(std.math.clamp(@floor(bind.fieldNum(l, t, "hp", 1)), 0, 32767));
        _ = c.lua_getfield(l, t, "color");
        kd.color = if (c.lua_type(l, -1) == c.TNIL) rl.Color.white else (bind.toColor(l, -1) orelse rl.Color.white);
        c.lua_pop(l, 1);
        _ = c.lua_getfield(l, t, "frames");
        if (c.lua_type(l, -1) == c.TTABLE) {
            const ft = c.lua_gettop(l);
            const n = c.lua_rawlen(l, ft);
            var i: c.Integer = 1;
            while (i <= n) : (i += 1) {
                _ = c.lua_rawgeti(l, ft, i);
                const fi = c.lua_gettop(l);
                const w: f32 = @floatCast(bind.fieldNum(l, fi, "w", 0));
                const h: f32 = @floatCast(bind.fieldNum(l, fi, "h", 0));
                try kd.frames.append(engine.gpa, .{
                    .x = @floatCast(bind.fieldNum(l, fi, "x", 0)),
                    .y = @floatCast(bind.fieldNum(l, fi, "y", 0)),
                    .w = w,
                    .h = h,
                    .ox = @floatCast(bind.fieldNum(l, fi, "ox", w / 2)),
                    .oy = @floatCast(bind.fieldNum(l, fi, "oy", h)),
                });
                c.lua_pop(l, 1);
            }
        }
        c.lua_pop(l, 1);
        if (kd.frames.items.len == 0) if (kd.slot) |s| {
            const tx = gfx.tex(s);
            const w: f32 = @floatFromInt(tx.w);
            const h: f32 = @floatFromInt(tx.h);
            try kd.frames.append(engine.gpa, .{ .x = 0, .y = 0, .w = w, .h = h, .ox = w / 2, .oy = h });
        };
        _ = c.lua_getfield(l, t, "body");
        kd.solid = false;
        if (c.lua_type(l, -1) == c.TTABLE) {
            const b = c.lua_gettop(l);
            kd.solid = true;
            kd.bw = @floatCast(bind.fieldNum(l, b, "w", 16));
            kd.bh = @floatCast(bind.fieldNum(l, b, "h", 8));
            kd.box = @floatCast(bind.fieldNum(l, b, "ox", -kd.bw / 2));
            kd.boy = @floatCast(bind.fieldNum(l, b, "oy", -kd.bh));
            kd.layer = @intFromFloat(std.math.clamp(@floor(bind.fieldNum(l, b, "layer", 1)), 0, 4294967295));
        }
        c.lua_pop(l, 1);
        kd.defined = true;
    }

    const AddOpts = struct { variant: u8 = 0, stage: u8 = 0, hp: ?i16 = null, data: i32 = 0, due: i64 = 0 };

    fn add(self: *Props, k: i64, x: f32, y: f32, opts: ?AddOpts) !i64 {
        const o = opts orelse AddOpts{};
        if (k < 0 or k >= max_kinds) return bind.fail("unknown prop kind {d}", .{k});
        const s = self.data.add(@intCast(k), x, y, o.variant, o.stage, o.hp, o.data) catch |err| switch (err) {
            error.UnknownKind => return bind.fail("unknown prop kind {d} (define it with props:kind)", .{k}),
            else => return err,
        };
        if (o.due > 0) try self.data.setDue(s, o.due);
        return self.data.idOf(s);
    }
    fn remove(self: *Props, id: i64) bool {
        const s = self.data.slotOf(id) orelse return false;
        self.data.remove(s);
        return true;
    }
    fn has(self: *Props, id: i64) bool {
        return self.data.slotOf(id) != null;
    }
    fn get(l: *c.State, self: *Props, id: i64) bind.Pushed {
        const s = self.data.slotOf(id) orelse {
            c.lua_pushnil(l);
            return .{ .n = 1 };
        };
        const p = self.data.props.items[s];
        c.lua_createtable(l, 0, 9);
        bind.setInt(l, -1, "id", id);
        bind.setInt(l, -1, "kind", p.kind);
        bind.setNum(l, -1, "x", p.x);
        bind.setNum(l, -1, "y", p.y);
        bind.setInt(l, -1, "variant", p.variant);
        bind.setInt(l, -1, "stage", p.stage);
        bind.setInt(l, -1, "hp", p.hp);
        bind.setInt(l, -1, "data", p.data);
        bind.setInt(l, -1, "due", p.due);
        return .{ .n = 1 };
    }

    const SetFields = struct {
        x: ?f32 = null,
        y: ?f32 = null,
        variant: ?u8 = null,
        stage: ?u8 = null,
        hp: ?i16 = null,
        data: ?i32 = null,
        due: ?i64 = null,
        kind: ?u16 = null,
    };

    fn set(self: *Props, id: i64, f: SetFields) !void {
        const s = try self.slot(id);
        const d = self.data;
        var p = &d.props.items[s];
        if (f.kind) |k| {
            if (d.kind(k) == null) return bind.fail("unknown prop kind {d}", .{k});
            d.detachBody(s);
            p.kind = k;
        }
        if (f.variant) |v| p.variant = v;
        if (f.stage) |v| p.stage = v;
        if (f.hp) |v| p.hp = v;
        if (f.data) |v| p.data = v;
        if (f.x != null or f.y != null or f.kind != null or f.stage != null) {
            try d.moveTo(s, f.x orelse p.x, f.y orelse p.y);
            p = &d.props.items[s];
        }
        if (f.due) |v| try d.setDue(s, v);
    }
    fn hit(self: *Props, id: i64, amount: i64) i64 {
        const s = self.data.slotOf(id) orelse return -1;
        var p = &self.data.props.items[s];
        const left = @max(0, @as(i64, p.hp) - amount);
        p.hp = @intCast(@min(left, 32767));
        return left;
    }

    fn pushIds(l: *c.State, self: *Props, list: []const u32) void {
        c.lua_createtable(l, @intCast(list.len), 0);
        for (list, 0..) |s, k| {
            c.lua_pushinteger(l, self.data.idOf(s));
            c.lua_rawseti(l, -2, @intCast(k + 1));
        }
    }

    fn at(l: *c.State, self: *Props, x: f32, y: f32, r: f32, k: ?u16) !bind.Pushed {
        const d = self.data;
        try d.gather(x - r, y - r, r * 2, r * 2, k);
        var j: usize = 0;
        d.dist.clearRetainingCapacity();
        for (d.scratch.items) |s| {
            const p = d.props.items[s];
            const dx = p.x - x;
            const dy = p.y - y;
            const d2 = dx * dx + dy * dy;
            if (d2 <= r * r) {
                d.scratch.items[j] = s;
                j += 1;
                try d.dist.append(engine.gpa, d2);
            }
        }
        d.scratch.shrinkRetainingCapacity(j);
        const perm = try engine.gpa.alloc(usize, j);
        defer engine.gpa.free(perm);
        for (0..j) |i| perm[i] = i;
        const Ctx = struct {
            d: *const PropsData,
            fn less(ctx: @This(), a: usize, b: usize) bool {
                const da = ctx.d.dist.items[a];
                const db = ctx.d.dist.items[b];
                if (da != db) return da < db;
                return ctx.d.idOf(ctx.d.scratch.items[a]) < ctx.d.idOf(ctx.d.scratch.items[b]);
            }
        };
        std.mem.sort(usize, perm, Ctx{ .d = d }, Ctx.less);
        const sorted = try engine.gpa.alloc(u32, j);
        defer engine.gpa.free(sorted);
        for (perm, 0..) |p, i| sorted[i] = d.scratch.items[p];
        pushIds(l, self, sorted);
        return .{ .n = 1 };
    }
    fn rect(l: *c.State, self: *Props, x: f32, y: f32, w: f32, h: f32, k: ?u16) !bind.Pushed {
        try self.data.gather(x, y, w, h, k);
        self.data.sortSlots(self.data.scratch.items);
        pushIds(l, self, self.data.scratch.items);
        return .{ .n = 1 };
    }
    fn count(self: *Props, k: ?u16) usize {
        const kf = k orelse return self.data.live;
        var n: usize = 0;
        for (self.data.props.items) |p| {
            if (p.alive and p.kind == kf) n += 1;
        }
        return n;
    }
    fn bindPhysics(l: *c.State, self: *Props, w: *physics.World) void {
        self.data.unbindBodies();
        self.data.phys = w.data;
        // keep the physics world alive as long as these props use it
        c.lua_pushvalue(l, 2);
        _ = c.lua_setiuservalue(l, 1, 1);
    }
    fn activate(l: *c.State, self: *Props, chunks: bind.Table) !void {
        const n: usize = @intCast(c.lua_rawlen(l, chunks.idx));
        var list: std.ArrayList([2]i32) = .empty;
        defer list.deinit(engine.gpa);
        var i: usize = 1;
        while (i + 1 <= n) : (i += 2) {
            _ = c.lua_rawgeti(l, chunks.idx, @intCast(i));
            _ = c.lua_rawgeti(l, chunks.idx, @intCast(i + 1));
            try list.append(engine.gpa, .{ @intCast(c.lua_tointegerx(l, -2, null)), @intCast(c.lua_tointegerx(l, -1, null)) });
            c.lua_pop(l, 2);
        }
        try self.data.activate(list.items);
    }
    fn activateAll(self: *Props) !void {
        var list: std.ArrayList([2]i32) = .empty;
        defer list.deinit(engine.gpa);
        var it = self.data.chunks.keyIterator();
        while (it.next()) |k| {
            try list.append(engine.gpa, .{ @bitCast(@as(u32, @truncate(k.* >> 32))), @bitCast(@as(u32, @truncate(k.*))) });
        }
        try self.data.activate(list.items);
        self.data.all_active = true;
    }
    fn remap(l: *c.State, self: *Props, map: bind.Table) !void {
        const d = self.data;
        for (d.props.items, 0..) |*p, s| {
            if (!p.alive) continue;
            _ = c.lua_rawgeti(l, map.idx, p.kind);
            if (c.lua_type(l, -1) == c.TNUMBER) {
                const nk: u16 = @intCast(std.math.clamp(c.lua_tointegerx(l, -1, null), 0, max_kinds - 1));
                if (nk != p.kind) {
                    d.detachBody(@intCast(s));
                    p.kind = nk;
                    if (d.all_active or d.active.contains(PropsData.key(p.cx, p.cy))) try d.attachBody(@intCast(s));
                }
            }
            c.lua_pop(l, 1);
        }
    }
    fn fromBody(self: *Props, body: i64) ?i64 {
        const idx: u32 = @intCast(body & 0xFFFFF);
        if (idx < 1) return null;
        const s = self.data.body_to_slot.get(idx - 1) orelse return null;
        return self.data.idOf(s);
    }
    fn takeDue(l: *c.State, self: *Props, tick: i64) !bind.Pushed {
        const d = self.data;
        var out: std.ArrayList(u32) = .empty;
        defer out.deinit(engine.gpa);
        while (d.heap.items.len > 0 and d.heap.items[0].due <= tick) {
            const e = d.heapPop().?;
            var p = &d.props.items[e.slot];
            if (!p.alive or p.gen != e.gen or p.due != e.due) continue; // stale entry
            p.due = 0;
            try out.append(engine.gpa, e.slot);
        }
        pushIds(l, self, out.items);
        return .{ .n = 1 };
    }
    fn beginDraw(self: *Props, x: f32, y: f32, w: f32, h: f32) !usize {
        return self.data.beginDraw(x, y, w, h);
    }
    fn drawUntil(self: *Props, y: f32) void {
        self.data.drawUntil(y);
    }
    fn drawRest(self: *Props) void {
        self.data.drawRest();
    }
    fn drawnCount(self: *Props) usize {
        return self.data.drawn;
    }
    fn save(l: *c.State, self: *Props) !bind.Pushed {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(engine.gpa);
        try self.data.encode(&buf);
        bind.pushStr(l, buf.items);
        return .{ .n = 1 };
    }
    fn load(self: *Props, bytes: []const u8) !void {
        self.data.decode(bytes) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return bind.fail("props: cannot load ({s})", .{@errorName(err)}),
        };
    }
    fn hashLua(self: *Props) !i64 {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(engine.gpa);
        try self.data.encode(&buf);
        return @bitCast(std.hash.Wyhash.hash(0x70726f70, buf.items));
    }
    fn clear(self: *Props) void {
        const d = self.data;
        d.unbindBodies();
        var it = d.chunks.valueIterator();
        while (it.next()) |list| list.deinit(engine.gpa);
        d.chunks.clearRetainingCapacity();
        d.props.clearRetainingCapacity();
        d.free.clearRetainingCapacity();
        d.heap.clearRetainingCapacity();
        d.body_to_slot.clearRetainingCapacity();
        d.visible.clearRetainingCapacity();
        d.live = 0;
    }
    fn chunkOfLua(self: *Props, x: f32, y: f32) struct { i32, i32 } {
        return .{ self.data.chunkOf(x), self.data.chunkOf(y) };
    }

    pub fn luaGc(self: *Props) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ module API
pub const lua_api = .{
    .new = newProps,
};

pub const lua_docs = .{
    .new = .{ "opts?: {chunk?: number}", "moon.Props", "Create a prop store with chunks of `chunk` pixels (default 512; use the world's chunk size)." },
};

const NewOpts = struct { chunk: f32 = 512 };

fn newProps(l: *c.State, opts: ?NewOpts) !bind.Pushed {
    const o = opts orelse NewOpts{};
    const d = try engine.gpa.create(PropsData);
    d.* = .{ .chunk = @max(16, o.chunk) };
    _ = bind.pushUser(l, Props, .{ .data = d });
    c.lua_pushnil(l);
    _ = c.lua_setiuservalue(l, -2, 1);
    return .{ .n = 1 };
}

// ================================================================ tests
test "props add, chunks, timers and save round trip" {
    const d = try engine.gpa.create(PropsData);
    d.* = .{ .chunk = 100 };
    defer {
        d.deinit();
        engine.gpa.destroy(d);
    }
    try d.kinds.append(engine.gpa, .{ .defined = true, .hp = 3 });
    const a = try d.add(0, 10, 10, 0, 0, null, 7);
    const b = try d.add(0, 250, 10, 1, 2, 5, 0);
    try std.testing.expectEqual(@as(i16, 3), d.props.items[a].hp);
    try std.testing.expectEqual(@as(i16, 5), d.props.items[b].hp);
    try d.setDue(b, 50);
    try d.setDue(a, 20);
    try std.testing.expectEqual(@as(u32, a), d.heapPop().?.slot);
    try d.gather(0, 0, 100, 100, null);
    try std.testing.expectEqual(@as(usize, 1), d.scratch.items.len);
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(engine.gpa);
    try d.encode(&buf);
    d.remove(a);
    try d.decode(buf.items);
    try std.testing.expectEqual(@as(usize, 2), d.live);
    try std.testing.expectEqual(@as(i32, 7), d.props.items[a].data);
    var buf2: std.ArrayList(u8) = .empty;
    defer buf2.deinit(engine.gpa);
    try d.encode(&buf2);
    try std.testing.expectEqualSlices(u8, buf.items, buf2.items);
}
