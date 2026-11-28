//! moon.replica — snapshot encoding for authoritative rooms (moon.netplay).
//!
//! A Replica keeps the last encoded bytes of every synced field of every entity. Each send frame
//! the room calls `frame()`, `put`s its synced entities and calls `finish()`. `put` reads and
//! encodes each field once, whatever the number of players, and gives a field a new version (the
//! frame number) when its bytes change. Entities not put in a frame are gone.
//!
//! A View is one client. It remembers, per entity, the frame whose state that client has, and
//! builds its snapshot by copying the bytes of the fields changed since then ("encode once, send
//! to many"). Two baselines:
//!   - sent:  for reliable, ordered transports (WebSocket): what was sent is what the client has.
//!   - acked: for unreliable ones: the last frame the client acknowledged (`ack(seq)`, a ring of the
//!            last 64 snapshots). Until then the same changes are sent again.
//!
//! Area of interest: everything, a circle or a rectangle. An entity the client knows stays in view
//! until it is `margin` beyond the edge, so it does not flicker in and out. `always` entities and
//! the view's own entity are always in view. Leaving entities are listed as `gone` (destroyed) or
//! `out` (out of view, or vanished: stashed players).
//!
//! A byte budget per snapshot sends the own entity first, then the entities with the most
//! accumulated priority (weight, doubled close to the centre of a circle); the rest wait and gain
//! priority. Entities that did not change for `sleep` frames are re-read only every `rescan` frames
//! (round robin by id) unless touched.
//!
//! The snapshot is MessagePack bytes for moon.net.send_packed: the header table's entries plus
//! ents = { [id] = { field = value, prefab = (new entities), _nil = { fields now nil } } },
//! gone = { ids }, out = { ids }, seq = frame (acked views), full = true (the first snapshot).
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const pack = @import("pack.zig");

pub const lua_name = "replica";
pub const lua_types = .{ Replica, View };

const Buf = std.ArrayList(u8);
const none: u32 = std.math.maxInt(u32);
const ring_len = 64;
const max_layouts = 512;

// ================================================================ MessagePack writing

fn put8(b: *Buf, v: u8) !void {
    try b.append(engine.gpa, v);
}

fn putBe(b: *Buf, comptime T: type, v: T) !void {
    var tmp: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &tmp, v, .big);
    try b.appendSlice(engine.gpa, &tmp);
}

fn mpInt(b: *Buf, v: i64) !void {
    if (v >= 0 and v <= 0x7f) return put8(b, @intCast(v));
    if (v >= -32 and v < 0) return put8(b, @bitCast(@as(i8, @intCast(v))));
    if (v >= std.math.minInt(i16) and v <= std.math.maxInt(i16)) {
        try put8(b, 0xd1);
        return putBe(b, i16, @intCast(v));
    }
    if (v >= std.math.minInt(i32) and v <= std.math.maxInt(i32)) {
        try put8(b, 0xd2);
        return putBe(b, i32, @intCast(v));
    }
    try put8(b, 0xd3);
    try putBe(b, i64, v);
}

fn mpStr(b: *Buf, s: []const u8) !void {
    if (s.len < 32) {
        try put8(b, 0xa0 | @as(u8, @intCast(s.len)));
    } else if (s.len <= 0xff) {
        try put8(b, 0xd9);
        try put8(b, @intCast(s.len));
    } else if (s.len <= 0xffff) {
        try put8(b, 0xda);
        try putBe(b, u16, @intCast(s.len));
    } else {
        try put8(b, 0xdb);
        try putBe(b, u32, @intCast(s.len));
    }
    try b.appendSlice(engine.gpa, s);
}

fn mpHeader(b: *Buf, n: usize, fix: u8, b16: u8, b32: u8) !void {
    if (n < 16) return put8(b, fix | @as(u8, @intCast(n)));
    if (n <= 0xffff) {
        try put8(b, b16);
        return putBe(b, u16, @intCast(n));
    }
    try put8(b, b32);
    try putBe(b, u32, @intCast(n));
}

fn mpMap(b: *Buf, n: usize) !void {
    try mpHeader(b, n, 0x80, 0xde, 0xdf);
}

fn mpArray(b: *Buf, n: usize) !void {
    try mpHeader(b, n, 0x90, 0xdc, 0xdd);
}

/// Entry count and body of an encoded map (null when the bytes are not a map).
fn splitMap(bytes: []const u8) ?struct { n: usize, body: []const u8 } {
    if (bytes.len == 0) return null;
    const b = bytes[0];
    if (b >= 0x80 and b <= 0x8f) return .{ .n = b & 0x0f, .body = bytes[1..] };
    if (b == 0xde and bytes.len >= 3) return .{ .n = std.mem.readInt(u16, bytes[1..3], .big), .body = bytes[3..] };
    if (b == 0xdf and bytes.len >= 5) return .{ .n = std.mem.readInt(u32, bytes[1..5], .big), .body = bytes[5..] };
    // an empty table encodes as an empty map; an array header with no entries is one too
    if (b == 0x90) return .{ .n = 0, .body = bytes[1..] };
    return null;
}

// ================================================================ data

/// A field list (the `fields` table passed to put), with the encoded key of each name.
const Layout = struct {
    names: std.ArrayList([]u8) = .empty,
    keys: Buf = .empty,
    key_end: std.ArrayList(u32) = .empty,
    xi: u32 = none,
    yi: u32 = none,
    checked: u32 = 0,

    fn len(self: *const Layout) usize {
        return self.names.items.len;
    }

    fn key(self: *const Layout, i: usize) []const u8 {
        const start: usize = if (i == 0) 0 else self.key_end.items[i - 1];
        return self.keys.items[start..self.key_end.items[i]];
    }

    fn deinit(self: *Layout) void {
        for (self.names.items) |n| engine.gpa.free(n);
        self.names.deinit(engine.gpa);
        self.keys.deinit(engine.gpa);
        self.key_end.deinit(engine.gpa);
    }
};

const Field = struct {
    /// frame of the last change (0 = never had a value)
    version: u32 = 0,
    /// encoded value; empty = nil
    bytes: Buf = .empty,
};

const Ent = struct {
    id: i64 = 0,
    /// unique per appearance of an entity (0 = free slot)
    life: u32 = 0,
    alive: bool = false,
    vanished: bool = false,
    touched: bool = false,
    always: bool = false,
    /// frame it was removed: kept as a tombstone until the next finish
    died: u32 = 0,
    seen: u32 = 0,
    /// frame of the latest field change (or of its appearance)
    changed: u32 = 0,
    priority: f64 = 1,
    x: f64 = 0,
    y: f64 = 0,
    layout: u32 = none,
    /// encoded prefab name
    prefab: Buf = .empty,
    /// parallel to the layout's names
    fields: std.ArrayList(Field) = .empty,

    fn deinit(self: *Ent) void {
        for (self.fields.items) |*f| f.bytes.deinit(engine.gpa);
        self.fields.deinit(engine.gpa);
        self.prefab.deinit(engine.gpa);
    }
};

pub const ReplicaData = struct {
    ents: std.ArrayList(Ent) = .empty,
    free: std.ArrayList(u32) = .empty,
    by_id: std.AutoHashMapUnmanaged(i64, u32) = .empty,
    layouts: std.ArrayList(Layout) = .empty,
    by_ptr: std.AutoHashMapUnmanaged(usize, u32) = .empty,
    frame: u32 = 0,
    lives: u32 = 0,
    sleep: u32 = 0,
    rescan: u32 = 4,
    live: usize = 0,
    /// fields read and entities skipped as asleep in the current frame
    reads: usize = 0,
    skipped: usize = 0,

    fn deinit(self: *ReplicaData) void {
        for (self.ents.items) |*e| e.deinit();
        self.ents.deinit(engine.gpa);
        self.free.deinit(engine.gpa);
        self.by_id.deinit(engine.gpa);
        for (self.layouts.items) |*l| l.deinit();
        self.layouts.deinit(engine.gpa);
        self.by_ptr.deinit(engine.gpa);
    }

    fn layoutMatches(l: *c.State, list: c_int, lay: *const Layout) bool {
        if (c.lua_rawlen(l, list) != lay.len()) return false;
        for (lay.names.items, 0..) |name, i| {
            _ = c.lua_rawgeti(l, list, @intCast(i + 1));
            defer c.lua_pop(l, 1);
            if (c.lua_type(l, -1) != c.TSTRING) return false;
            if (!std.mem.eql(u8, bind.toStr(l, -1).?, name)) return false;
        }
        return true;
    }

    fn remember(self: *ReplicaData, ptr: usize, li: u32) !void {
        // lists rebuilt on every call would fill the map: it only caches
        if (self.by_ptr.count() >= 4096) self.by_ptr.clearRetainingCapacity();
        try self.by_ptr.put(engine.gpa, ptr, li);
    }

    /// The layout of the field list at `list` (checked once per frame by content).
    fn layoutFor(self: *ReplicaData, l: *c.State, list: c_int) !u32 {
        const ptr = @intFromPtr(c.lua_topointer(l, list));
        if (self.by_ptr.get(ptr)) |li| {
            const lay = &self.layouts.items[li];
            if (lay.checked == self.frame) return li;
            if (layoutMatches(l, list, lay)) {
                lay.checked = self.frame;
                return li;
            }
        }
        for (self.layouts.items, 0..) |*lay, i| {
            if (layoutMatches(l, list, lay)) {
                lay.checked = self.frame;
                try self.remember(ptr, @intCast(i));
                return @intCast(i);
            }
        }
        if (self.layouts.items.len >= max_layouts) return bind.fail("more than {d} different field lists", .{max_layouts});
        var lay: Layout = .{};
        errdefer lay.deinit();
        const n = c.lua_rawlen(l, list);
        var i: c.Integer = 1;
        while (i <= n) : (i += 1) {
            _ = c.lua_rawgeti(l, list, i);
            defer c.lua_pop(l, 1);
            if (c.lua_type(l, -1) != c.TSTRING) return bind.fail("field names must be strings (entry {d} is a {s})", .{ i, bind.typeName(l, -1) });
            const s = bind.toStr(l, -1).?;
            const at: u32 = @intCast(lay.names.items.len);
            const own = try engine.gpa.dupe(u8, s);
            lay.names.append(engine.gpa, own) catch |e| {
                engine.gpa.free(own);
                return e;
            };
            try mpStr(&lay.keys, s);
            try lay.key_end.append(engine.gpa, @intCast(lay.keys.items.len));
            if (std.mem.eql(u8, s, "x")) lay.xi = at;
            if (std.mem.eql(u8, s, "y")) lay.yi = at;
        }
        lay.checked = self.frame;
        try self.layouts.append(engine.gpa, lay);
        const li: u32 = @intCast(self.layouts.items.len - 1);
        try self.remember(ptr, li);
        return li;
    }

    fn alloc(self: *ReplicaData, id: i64) !u32 {
        const slot: u32 = if (self.free.pop()) |s| s else blk: {
            try self.ents.append(engine.gpa, .{});
            break :blk @intCast(self.ents.items.len - 1);
        };
        errdefer self.free.append(engine.gpa, slot) catch {};
        try self.by_id.put(engine.gpa, id, slot);
        self.lives +%= 1;
        if (self.lives == 0) self.lives = 1;
        const e = &self.ents.items[slot];
        // the slot keeps the buffers of its previous entity
        e.id = id;
        e.life = self.lives;
        e.alive = true;
        e.vanished = false;
        e.touched = false;
        e.died = 0;
        e.seen = 0;
        e.changed = self.frame;
        e.layout = none;
        e.prefab.clearRetainingCapacity();
        self.live += 1;
        return slot;
    }

    fn finish(self: *ReplicaData) !usize {
        for (self.ents.items, 0..) |*e, i| {
            if (e.alive) {
                if (e.seen != self.frame) {
                    e.alive = false;
                    e.died = self.frame;
                    _ = self.by_id.remove(e.id);
                    self.live -= 1;
                }
            } else if (e.life != 0 and e.died != self.frame) {
                e.life = 0;
                try self.free.append(engine.gpa, @intCast(i));
            }
        }
        return self.live;
    }
};

const Aoi = enum { all, circle, rect };

const Known = struct {
    /// life of the entity this client has (0 = nothing)
    life: u32 = 0,
    /// sent: frame last sent; acked: frame last acknowledged (0 = none yet)
    base: u32 = 0,
    id: i64 = 0,
    /// acked views: 1 = gone sent, 2 = out sent, waiting for an ack
    leaving: u8 = 0,
    prio: f64 = 0,
    prio_life: u32 = 0,
};

const leave_gone: u8 = 1;
const leave_out: u8 = 2;

const SentItem = struct { slot: u32, life: u32, leave: bool };

const Sent = struct {
    seq: u32 = 0,
    items: std.ArrayList(SentItem) = .empty,
};

pub const ViewData = struct {
    rep: *ReplicaData,
    acked: bool = false,
    budget: usize = 0,
    known: std.ArrayList(Known) = .empty,
    aoi: Aoi = .all,
    cx: f64 = 0,
    cy: f64 = 0,
    r: f64 = 0,
    x0: f64 = 0,
    y0: f64 = 0,
    x1: f64 = 0,
    y1: f64 = 0,
    margin: f64 = 0,
    own: ?i64 = null,
    fresh: bool = true,
    ring: [ring_len]Sent = @splat(.{}),
    gone: std.ArrayList(i64) = .empty,
    outs: std.ArrayList(i64) = .empty,
    cands: std.ArrayList(u32) = .empty,
    body: Buf = .empty,
    out: Buf = .empty,
    pending: usize = 0,
    last_bytes: usize = 0,
    last_ents: usize = 0,

    fn deinit(self: *ViewData) void {
        self.known.deinit(engine.gpa);
        for (&self.ring) |*r| r.items.deinit(engine.gpa);
        self.gone.deinit(engine.gpa);
        self.outs.deinit(engine.gpa);
        self.cands.deinit(engine.gpa);
        self.body.deinit(engine.gpa);
        self.out.deinit(engine.gpa);
    }

    fn sees(self: *const ViewData, e: *const Ent, known: bool) bool {
        const m: f64 = if (known) self.margin else 0;
        switch (self.aoi) {
            .all => return true,
            .circle => {
                const rr = self.r + m;
                const dx = e.x - self.cx;
                const dy = e.y - self.cy;
                return dx * dx + dy * dy <= rr * rr;
            },
            .rect => return e.x >= self.x0 - m and e.x <= self.x1 + m and e.y >= self.y0 - m and e.y <= self.y1 + m,
        }
    }

    fn inView(self: *const ViewData, e: *const Ent, known: bool) bool {
        if (e.always) return true;
        if (self.own) |o| if (o == e.id) return true;
        return self.sees(e, known);
    }

    fn weight(self: *const ViewData, e: *const Ent) f64 {
        if (self.aoi == .circle and self.r > 0) {
            const dx = e.x - self.cx;
            const dy = e.y - self.cy;
            return e.priority * (2 - @min(1, @sqrt(dx * dx + dy * dy) / self.r));
        }
        return e.priority;
    }

    fn isOwn(self: *const ViewData, e: *const Ent) bool {
        if (self.own) |o| return o == e.id;
        return false;
    }

    fn encodeEnt(self: *ViewData, d: *ReplicaData, e: *const Ent, full: bool, base: u32) !void {
        const b = &self.body;
        var n: usize = 0;
        var nils: usize = 0;
        for (e.fields.items) |f| {
            const include = if (full) f.version > 0 else f.version > base;
            if (!include) continue;
            if (f.bytes.items.len > 0) n += 1 else nils += 1;
        }
        if (full) n += 1;
        if (nils > 0) n += 1;
        try mpInt(b, e.id);
        try mpMap(b, n);
        if (full) {
            try mpStr(b, "prefab");
            if (e.prefab.items.len > 0) try b.appendSlice(engine.gpa, e.prefab.items) else try put8(b, 0xc0);
        }
        if (e.layout == none) return;
        const lay = &d.layouts.items[e.layout];
        for (e.fields.items, 0..) |f, i| {
            const include = if (full) f.version > 0 else f.version > base;
            if (!include or f.bytes.items.len == 0) continue;
            try b.appendSlice(engine.gpa, lay.key(i));
            try b.appendSlice(engine.gpa, f.bytes.items);
        }
        if (nils > 0) {
            try mpStr(b, "_nil");
            try mpArray(b, nils);
            for (e.fields.items, 0..) |f, i| {
                const include = if (full) f.version > 0 else f.version > base;
                if (!include or f.bytes.items.len > 0) continue;
                try b.appendSlice(engine.gpa, lay.key(i));
            }
        }
    }

    const Order = struct {
        view: *const ViewData,
        ents: []const Ent,
        fn lessThan(ctx: Order, a: u32, b: u32) bool {
            const ea = &ctx.ents[a];
            const eb = &ctx.ents[b];
            const oa = ctx.view.isOwn(ea);
            const ob = ctx.view.isOwn(eb);
            if (oa != ob) return oa;
            const pa = ctx.view.known.items[a].prio;
            const pb = ctx.view.known.items[b].prio;
            if (pa != pb) return pa > pb;
            return a < b;
        }
    };

    /// Build the snapshot into `out`; false when there is nothing to send.
    fn build(self: *ViewData, l: *c.State, header: ?c_int, force: bool) !bool {
        const d = self.rep;
        const frame = d.frame;
        while (self.known.items.len < d.ents.items.len) try self.known.append(engine.gpa, .{});
        self.gone.clearRetainingCapacity();
        self.outs.clearRetainingCapacity();
        self.cands.clearRetainingCapacity();
        self.body.clearRetainingCapacity();
        var rec: ?*Sent = null;
        if (self.acked) {
            const r = &self.ring[frame % ring_len];
            r.seq = frame;
            r.items.clearRetainingCapacity();
            rec = r;
        }

        // entities the client has that are gone or out of view
        for (self.known.items, 0..) |*k, slot| {
            if (k.life == 0) continue;
            const e = &d.ents.items[slot];
            var kind = k.leaving;
            if (kind == 0) {
                if (e.life != k.life) {
                    kind = leave_gone;
                } else if (!e.alive) {
                    kind = if (e.vanished) leave_out else leave_gone;
                } else if (!self.inView(e, true)) {
                    kind = leave_out;
                } else continue;
            }
            try (if (kind == leave_gone) &self.gone else &self.outs).append(engine.gpa, k.id);
            if (rec) |r| {
                k.leaving = kind;
                try r.items.append(engine.gpa, .{ .slot = @intCast(slot), .life = k.life, .leave = true });
            } else {
                k.* = .{};
            }
        }

        // entities to send: new to this client, or changed since its baseline
        for (d.ents.items, 0..) |*e, slot| {
            if (!e.alive) continue;
            const k = &self.known.items[slot];
            if (k.leaving != 0) continue;
            const knows = k.life == e.life;
            if (!self.inView(e, knows)) continue;
            if (knows and k.base != 0 and e.changed <= k.base) continue;
            if (k.prio_life != e.life) {
                k.prio = 0;
                k.prio_life = e.life;
            }
            k.prio += self.weight(e);
            try self.cands.append(engine.gpa, @intCast(slot));
        }
        if (self.budget > 0) {
            std.mem.sort(u32, self.cands.items, Order{ .view = self, .ents = d.ents.items }, Order.lessThan);
        }

        var n_ents: usize = 0;
        for (self.cands.items) |slot| {
            const e = &d.ents.items[slot];
            const k = &self.known.items[slot];
            const knows = k.life == e.life;
            const start = self.body.items.len;
            try self.encodeEnt(d, e, !knows or k.base == 0, k.base);
            if (self.budget > 0 and n_ents > 0 and self.body.items.len > self.budget) {
                self.body.shrinkRetainingCapacity(start);
                break;
            }
            n_ents += 1;
            if (!knows) k.* = .{ .life = e.life, .id = e.id, .prio_life = e.life };
            if (!self.acked) k.base = frame;
            k.prio = 0;
            if (rec) |r| try r.items.append(engine.gpa, .{ .slot = slot, .life = e.life, .leave = false });
        }
        self.pending = self.cands.items.len - n_ents;
        self.last_ents = n_ents;

        if (n_ents == 0 and self.gone.items.len == 0 and self.outs.items.len == 0 and !self.fresh and !force) {
            if (rec) |r| r.seq = 0;
            self.last_bytes = 0;
            return false;
        }

        self.out.clearRetainingCapacity();
        var hn: usize = 0;
        var hbody: []const u8 = &.{};
        if (header) |h| {
            const hb = try pack.encodeToBuffer(l, h, true);
            const m = splitMap(hb) orelse return bind.fail("the header must be a table with string keys", .{});
            hn = m.n;
            hbody = m.body;
        }
        var extra: usize = 0;
        if (n_ents > 0) extra += 1;
        if (self.gone.items.len > 0) extra += 1;
        if (self.outs.items.len > 0) extra += 1;
        if (self.acked) extra += 1;
        if (self.fresh) extra += 1;
        try mpMap(&self.out, hn + extra);
        try self.out.appendSlice(engine.gpa, hbody);
        if (n_ents > 0) {
            try mpStr(&self.out, "ents");
            try mpMap(&self.out, n_ents);
            try self.out.appendSlice(engine.gpa, self.body.items);
        }
        inline for (.{ .{ "gone", &self.gone }, .{ "out", &self.outs } }) |pair| {
            const list = pair[1];
            if (list.items.len > 0) {
                std.mem.sort(i64, list.items, {}, std.sort.asc(i64));
                try mpStr(&self.out, pair[0]);
                try mpArray(&self.out, list.items.len);
                for (list.items) |id| try mpInt(&self.out, id);
            }
        }
        if (self.acked) {
            try mpStr(&self.out, "seq");
            try mpInt(&self.out, frame);
        }
        if (self.fresh) {
            try mpStr(&self.out, "full");
            try put8(&self.out, 0xc3);
        }
        self.fresh = false;
        self.last_bytes = self.out.items.len;
        return true;
    }

    fn ack(self: *ViewData, seq: u32) bool {
        if (!self.acked or seq == 0) return false;
        const r = &self.ring[seq % ring_len];
        if (r.seq != seq) return false;
        for (r.items.items) |it| {
            if (it.slot >= self.known.items.len) continue;
            const k = &self.known.items[it.slot];
            if (k.life != it.life) continue;
            if (it.leave) {
                if (k.leaving != 0) k.* = .{};
            } else if (k.leaving == 0 and seq > k.base) {
                k.base = seq;
            }
        }
        r.seq = 0;
        return true;
    }

    fn reset(self: *ViewData) void {
        for (self.known.items) |*k| k.* = .{};
        for (&self.ring) |*r| r.seq = 0;
        self.fresh = true;
        self.pending = 0;
    }
};

// ================================================================ Lua types

pub const Replica = struct {
    pub const lua_meta = "moon.Replica";
    data: *ReplicaData,

    pub const lua_methods = .{
        .frame = frame,
        .put = put,
        .finish = finish,
        .vanish = vanish,
        .touch = touch,
        .view = newView,
        .has = has,
        .count = count,
        .stats = stats,
    };
    pub const lua_docs = .{
        .frame = .{ "", "integer", "Start a send frame; returns its number (1, 2, ...). Put every synced entity, then call finish." },
        .put = .{ "e: table, fields: string[], always?: boolean, priority?: number", "", "Read and encode the entity's fields (reads id, prefab once, x/y for the area of interest). Pass the same `fields` table for every entity of a kind and do not change it. always = in every view; priority = weight under a byte budget (default 1)." },
        .finish = .{ "", "integer", "End the frame: entities not put since frame() are gone. Returns the number of entities." },
        .vanish = .{ "id: integer", "boolean", "The entity is leaving without being destroyed (a stashed player): views list it under `out`, not `gone`. Call before it stops being put." },
        .touch = .{ "id: integer", "boolean", "Re-read a sleeping entity at its next put (after a change made while it slept)." },
        .view = .{ "opts?: {acked?: boolean, budget?: integer}", "moon.ReplicaView", "A client's view. acked = the baseline is what the client acknowledged (unreliable transports), else what was sent; budget = bytes of entities per snapshot (0 = no limit)." },
        .has = .{ "id: integer", "boolean", "The entity was put in the current frame (or the last finished one)." },
        .count = .{ "", "integer", "Number of live entities." },
        .stats = .{ "", "{entities: integer, frame: integer, reads: integer, asleep: integer, layouts: integer}", "Entities, frame number, fields read and entities skipped as asleep in the current frame, field lists." },
    };

    fn frame(self: *Replica) i64 {
        const d = self.data;
        d.frame += 1;
        d.reads = 0;
        d.skipped = 0;
        return d.frame;
    }

    fn put(l: *c.State, self: *Replica, e: bind.Table, list: bind.Table, always: ?bool, priority: ?f64) !void {
        const d = self.data;
        if (d.frame == 0) return bind.fail("call frame() before put()", .{});
        if (c.lua_checkstack(l, 4) == 0) return bind.fail("Lua stack overflow", .{});
        _ = c.lua_getfield(l, e.idx, "id");
        var ok: c_int = 0;
        const id = c.lua_tointegerx(l, -1, &ok);
        c.lua_pop(l, 1);
        if (ok == 0) return bind.fail("entity has no integer id", .{});
        const li = try d.layoutFor(l, list.idx);

        var fresh = false;
        const slot: u32 = if (d.by_id.get(id)) |s| s else blk: {
            fresh = true;
            break :blk try d.alloc(id);
        };
        const ent = &d.ents.items[slot];
        if (ent.seen == d.frame) return; // put twice in one frame
        ent.seen = d.frame;
        ent.always = always orelse false;
        ent.priority = priority orelse 1;
        if (fresh) {
            _ = c.lua_getfield(l, e.idx, "prefab");
            defer c.lua_pop(l, 1);
            if (c.lua_type(l, -1) == c.TSTRING) try mpStr(&ent.prefab, bind.toStr(l, -1).?);
        }

        // asleep: unchanged for `sleep` frames, re-read every `rescan` frames (spread by id)
        if (!fresh and !ent.touched and d.sleep > 0 and ent.layout == li and d.frame -% ent.changed >= d.sleep) {
            const spread: u32 = @truncate(@as(u64, @bitCast(id)));
            if ((d.frame +% spread) % d.rescan != 0) {
                d.skipped += 1;
                return;
            }
        }
        ent.touched = false;

        const lay = &d.layouts.items[li];
        const n = lay.len();
        if (ent.layout != li or ent.fields.items.len != n) {
            // a different field list: start over
            for (ent.fields.items) |*f| f.bytes.deinit(engine.gpa);
            ent.fields.clearRetainingCapacity();
            try ent.fields.appendNTimes(engine.gpa, .{}, n);
            ent.layout = li;
            ent.changed = d.frame;
        }
        var x: ?f64 = null;
        var y: ?f64 = null;
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, list.idx, @intCast(i + 1));
            _ = c.lua_rawget(l, e.idx); // the name is replaced by the entity's own field (no __index)
            defer c.lua_pop(l, 1);
            const t = c.lua_type(l, -1);
            if (t == c.TNUMBER) {
                if (i == lay.xi) x = c.lua_tonumberx(l, -1, null);
                if (i == lay.yi) y = c.lua_tonumberx(l, -1, null);
            }
            const bytes: []const u8 = switch (t) {
                c.TBOOLEAN, c.TNUMBER, c.TSTRING, c.TTABLE => try pack.encodeToBuffer(l, -1, true),
                else => &.{}, // nil, and what cannot travel (functions, userdata)
            };
            const f = &ent.fields.items[i];
            if (!std.mem.eql(u8, f.bytes.items, bytes)) {
                f.bytes.clearRetainingCapacity();
                try f.bytes.appendSlice(engine.gpa, bytes);
                f.version = d.frame;
                ent.changed = d.frame;
            }
        }
        d.reads += n;
        ent.x = x orelse bind.fieldNum(l, e.idx, "x", 0);
        ent.y = y orelse bind.fieldNum(l, e.idx, "y", 0);
    }

    fn finish(self: *Replica) !i64 {
        return @intCast(try self.data.finish());
    }

    fn vanish(self: *Replica, id: i64) bool {
        const slot = self.data.by_id.get(id) orelse return false;
        self.data.ents.items[slot].vanished = true;
        return true;
    }

    fn touch(self: *Replica, id: i64) bool {
        const slot = self.data.by_id.get(id) orelse return false;
        self.data.ents.items[slot].touched = true;
        return true;
    }

    const ViewOpts = struct { acked: bool = false, budget: i64 = 0 };

    fn newView(l: *c.State, self: *Replica, opts: ?ViewOpts) !bind.Pushed {
        const o = opts orelse ViewOpts{};
        const v = try engine.gpa.create(ViewData);
        v.* = .{ .rep = self.data, .acked = o.acked, .budget = @intCast(@max(0, o.budget)) };
        _ = bind.pushUser(l, View, .{ .data = v });
        // the view keeps its replica alive
        c.lua_pushvalue(l, 1);
        _ = c.lua_setiuservalue(l, -2, 1);
        return .{ .n = 1 };
    }

    fn has(self: *Replica, id: i64) bool {
        return self.data.by_id.contains(id);
    }

    fn count(self: *Replica) i64 {
        return @intCast(self.data.live);
    }

    fn stats(self: *Replica) struct { entities: i64, frame: i64, reads: i64, asleep: i64, layouts: i64 } {
        const d = self.data;
        return .{
            .entities = @intCast(d.live),
            .frame = d.frame,
            .reads = @intCast(d.reads),
            .asleep = @intCast(d.skipped),
            .layouts = @intCast(d.layouts.items.len),
        };
    }

    pub fn luaGc(self: *Replica) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

pub const View = struct {
    pub const lua_meta = "moon.ReplicaView";
    data: *ViewData,

    pub const lua_methods = .{
        .focus = focus,
        .area = area,
        .own = own,
        .set_budget = setBudget,
        .snapshot = snapshot,
        .ack = ackLua,
        .reset = resetLua,
        .knows = knows,
        .stats = stats,
    };
    pub const lua_docs = .{
        .focus = .{ "x?: number, y?: number, r?: number, margin?: number", "", "Area of interest: a circle (an entity the client knows stays until it is `margin` beyond it, default r/8). No arguments: everything." },
        .area = .{ "x0: number, y0: number, x1: number, y1: number, margin?: number", "", "Area of interest: a rectangle (corners), with a margin for known entities (default 0)." },
        .own = .{ "id?: integer", "", "The client's own entity: always in view and first under a budget." },
        .set_budget = .{ "bytes: integer", "", "Bytes of entities per snapshot (0 = no limit). The own entity always goes." },
        .snapshot = .{ "header?: table, force?: boolean", "string?", "The snapshot for this client as MessagePack bytes (send with moon.net.send_packed): header's entries plus ents / gone / out / seq / full. nil when nothing changed (unless force)." },
        .ack = .{ "seq: integer", "boolean", "Acked views: the client received the snapshot with this seq. false when it is unknown or too old (64 snapshots)." },
        .reset = .{ "", "", "Forget what the client has: the next snapshot is full (a reconnect)." },
        .knows = .{ "id: integer", "boolean", "The client has this entity (acked views: acknowledged)." },
        .stats = .{ "", "{known: integer, pending: integer, bytes: integer, ents: integer}", "Entities the client has, changed entities waiting for budget, size and entity count of the last snapshot." },
    };

    fn focus(self: *View, x: ?f64, y: ?f64, r: ?f64, margin: ?f64) void {
        const v = self.data;
        if (x == null or y == null or r == null) {
            v.aoi = .all;
            return;
        }
        v.aoi = .circle;
        v.cx = x.?;
        v.cy = y.?;
        v.r = @max(0, r.?);
        v.margin = @max(0, margin orelse v.r / 8);
    }

    fn area(self: *View, x0: f64, y0: f64, x1: f64, y1: f64, margin: ?f64) void {
        const v = self.data;
        v.aoi = .rect;
        v.x0 = @min(x0, x1);
        v.y0 = @min(y0, y1);
        v.x1 = @max(x0, x1);
        v.y1 = @max(y0, y1);
        v.margin = @max(0, margin orelse 0);
    }

    fn own(self: *View, id: ?i64) void {
        self.data.own = id;
    }

    fn setBudget(self: *View, bytes: i64) void {
        self.data.budget = @intCast(@max(0, bytes));
    }

    fn snapshot(l: *c.State, self: *View, header: ?bind.Table, force: ?bool) !bind.Pushed {
        const v = self.data;
        if (!try v.build(l, if (header) |h| h.idx else null, force orelse false)) {
            c.lua_pushnil(l);
            return .{ .n = 1 };
        }
        bind.pushStr(l, v.out.items);
        return .{ .n = 1 };
    }

    fn ackLua(self: *View, seq: i64) bool {
        if (seq <= 0 or seq > std.math.maxInt(u32)) return false;
        return self.data.ack(@intCast(seq));
    }

    fn resetLua(self: *View) void {
        self.data.reset();
    }

    fn knows(self: *View, id: i64) bool {
        const v = self.data;
        const slot = v.rep.by_id.get(id) orelse return false;
        if (slot >= v.known.items.len) return false;
        const k = v.known.items[slot];
        if (k.life != v.rep.ents.items[slot].life or k.leaving != 0) return false;
        return !v.acked or k.base != 0;
    }

    fn stats(self: *View) struct { known: i64, pending: i64, bytes: i64, ents: i64 } {
        const v = self.data;
        var n: i64 = 0;
        for (v.known.items) |k| {
            if (k.life != 0 and k.leaving == 0) n += 1;
        }
        return .{ .known = n, .pending = @intCast(v.pending), .bytes = @intCast(v.last_bytes), .ents = @intCast(v.last_ents) };
    }

    pub fn luaGc(self: *View) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ module API

pub const lua_api = .{
    .new = newReplica,
};

pub const lua_docs = .{
    .new = .{ "opts?: {sleep?: integer, rescan?: integer}", "moon.Replica", "Snapshot encoder for a room. sleep = frames without a change after which an entity is re-read only every `rescan` frames (default 0 = always read; rescan default 4)." },
};

const ReplicaOpts = struct { sleep: i64 = 0, rescan: i64 = 4 };

fn newReplica(l: *c.State, opts: ?ReplicaOpts) !bind.Pushed {
    const o = opts orelse ReplicaOpts{};
    const d = try engine.gpa.create(ReplicaData);
    d.* = .{
        .sleep = @intCast(std.math.clamp(o.sleep, 0, 1 << 30)),
        .rescan = @intCast(std.math.clamp(o.rescan, 1, 1 << 30)),
    };
    _ = bind.pushUser(l, Replica, .{ .data = d });
    return .{ .n = 1 };
}

// ================================================================ tests

test "replica header splitting" {
    try std.testing.expectEqual(@as(usize, 2), splitMap(&.{ 0x82, 1, 2, 3, 4 }).?.n);
    try std.testing.expectEqual(@as(usize, 0), splitMap(&.{0x90}).?.n);
    try std.testing.expect(splitMap(&.{0x91}) == null);
    var b: Buf = .empty;
    defer b.deinit(engine.gpa);
    try mpMap(&b, 20);
    try std.testing.expectEqual(@as(usize, 20), splitMap(b.items).?.n);
}
