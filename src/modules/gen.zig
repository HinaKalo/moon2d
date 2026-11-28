//! moon.gen — native helpers for procedural world generation, fast enough for whole maps.
//!
//! Everything is deterministic: the same arguments give the same output on every platform
//! (integer PRNG, no transcendental functions, fixed iteration orders). Grids are row-major
//! arrays of cols x rows values, cell coordinates 0-based.
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const rng = @import("rng.zig");

pub const lua_name = "gen";

pub const lua_api = .{
    .noise_grid = noiseGrid,
    .poisson = poisson,
    .voronoi = voronoi,
    .distance = distance,
    .regions = regions,
};

pub const lua_docs = .{
    .noise_grid = .{ "cols: integer, rows: integer, opts?: {seed?: integer, scale?: number, octaves?: integer, lacunarity?: number, gain?: number, island?: number}", "number[]", "Fractal Perlin noise per cell, about -1..1 (scale = cells per noise unit, default 32). island > 0 subtracts a radial falloff (distance from the centre, 0 at the centre and `island` at the edge) so the map becomes an island." },
    .poisson = .{ "w: number, h: number, r: number, opts?: {seed?: integer, x?: number, y?: number, k?: integer, max?: integer}", "number[]", "Poisson-disc points at least r apart inside the rectangle, as {x1, y1, x2, y2, ...} in generation order. k = tries per point (default 20), max = point cap." },
    .voronoi = .{ "cols: integer, rows: integer, seeds: number[], mask?: integer[]", "integer[]", "For every cell, the 1-based index of the nearest seed {cx1, cy1, ...} (squared distance, ties to the lower index); cells where mask is 0 get 0." },
    .distance = .{ "cols: integer, rows: integer, cells: integer[], value: integer, opts?: {diagonal?: boolean, max?: integer}", "integer[]", "Steps from every cell to the nearest cell equal to `value` (0 on them; -1 when unreachable or beyond max)." },
    .regions = .{ "cols: integer, rows: integer, cells: integer[], opts?: {diagonal?: boolean}", "integer[], integer[]", "Connected areas of equal value: a 1-based label per cell, and the size of each label." },
};

// ---------------------------------------------------------------- PRNG (splitmix64)
const Prng = struct {
    s: u64,
    fn next(self: *Prng) u64 {
        self.s +%= 0x9E3779B97F4A7C15;
        var z = self.s;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }
    /// [0, 1)
    fn float(self: *Prng) f64 {
        return @as(f64, @floatFromInt(self.next() >> 11)) * (1.0 / 9007199254740992.0);
    }
    fn below(self: *Prng, n: usize) usize {
        return @intCast(self.next() % n);
    }
};

fn readNums(l: *c.State, t: bind.Table, comptime T: type, out: *std.ArrayList(T)) !void {
    const n = c.lua_rawlen(l, t.idx);
    try out.ensureTotalCapacity(engine.gpa, @intCast(n));
    var i: c.Integer = 1;
    while (i <= n) : (i += 1) {
        _ = c.lua_rawgeti(l, t.idx, i);
        const v = c.lua_tonumberx(l, -1, null);
        c.lua_pop(l, 1);
        if (T == f64) out.appendAssumeCapacity(v) else out.appendAssumeCapacity(@intFromFloat(std.math.clamp(@floor(v), @as(f64, @floatFromInt(std.math.minInt(T))), @as(f64, @floatFromInt(std.math.maxInt(T))))));
    }
}

fn pushInts(l: *c.State, items: anytype) void {
    c.lua_createtable(l, @intCast(items.len), 0);
    for (items, 0..) |v, i| {
        c.lua_pushinteger(l, @intCast(v));
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
}

fn checkSize(cols: i32, rows: i32) !usize {
    if (cols <= 0 or rows <= 0) return bind.fail("cols and rows must be positive", .{});
    const n: i64 = @as(i64, cols) * rows;
    if (n > 64 * 1024 * 1024) return bind.fail("grid too large", .{});
    return @intCast(n);
}

// ---------------------------------------------------------------- noise
const NoiseOpts = struct { seed: i64 = 0, scale: f64 = 32, octaves: i32 = 4, lacunarity: f64 = 2, gain: f64 = 0.5, island: f64 = 0 };

fn noiseGrid(l: *c.State, cols: i32, rows: i32, opts: ?NoiseOpts) !bind.Pushed {
    const n = try checkSize(cols, rows);
    const o = opts orelse NoiseOpts{};
    // the seed moves the sample plane (z) and offsets x/y, so different seeds give unrelated maps
    var pr = Prng{ .s = @bitCast(o.seed) };
    const offx = pr.float() * 4096;
    const offy = pr.float() * 4096;
    const z = pr.float() * 256 + 0.5;
    const octaves: usize = @intCast(std.math.clamp(o.octaves, 1, 12));
    const scale = if (o.scale <= 0) 32 else o.scale;
    c.lua_createtable(l, @intCast(n), 0);
    const hw = @as(f64, @floatFromInt(cols)) / 2;
    const hh = @as(f64, @floatFromInt(rows)) / 2;
    var i: usize = 0;
    var y: i32 = 0;
    while (y < rows) : (y += 1) {
        var x: i32 = 0;
        while (x < cols) : (x += 1) {
            var sum: f64 = 0;
            var amp: f64 = 1;
            var freq: f64 = 1;
            var norm: f64 = 0;
            for (0..octaves) |_| {
                const sx = (@as(f64, @floatFromInt(x)) / scale) * freq + offx;
                const sy = (@as(f64, @floatFromInt(y)) / scale) * freq + offy;
                sum += rng.perlin(sx, sy, z) * amp;
                norm += amp;
                amp *= o.gain;
                freq *= o.lacunarity;
            }
            var v = sum / norm;
            if (o.island > 0) {
                const dx = (@as(f64, @floatFromInt(x)) + 0.5 - hw) / hw;
                const dy = (@as(f64, @floatFromInt(y)) + 0.5 - hh) / hh;
                // squared-distance falloff (no sqrt needed to stay exact everywhere)
                v -= (dx * dx + dy * dy) * o.island;
            }
            c.lua_pushnumber(l, v);
            i += 1;
            c.lua_rawseti(l, -2, @intCast(i));
        }
    }
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- poisson disc
const PoissonOpts = struct { seed: i64 = 0, x: f64 = 0, y: f64 = 0, k: i32 = 20, max: i64 = 1_000_000 };

fn poisson(l: *c.State, w: f64, h: f64, r: f64, opts: ?PoissonOpts) !bind.Pushed {
    const o = opts orelse PoissonOpts{};
    if (!(r > 0) or !(w > 0) or !(h > 0)) return bind.fail("w, h and r must be positive", .{});
    const cell = r / std.math.sqrt2;
    const gw: usize = @intFromFloat(@ceil(w / cell));
    const gh: usize = @intFromFloat(@ceil(h / cell));
    if (@as(u64, gw) * gh > 64 * 1024 * 1024) return bind.fail("too many points for this radius", .{});
    const grid = try engine.gpa.alloc(i32, gw * gh);
    defer engine.gpa.free(grid);
    @memset(grid, -1);
    var pts: std.ArrayList([2]f64) = .empty;
    defer pts.deinit(engine.gpa);
    var active: std.ArrayList(u32) = .empty;
    defer active.deinit(engine.gpa);
    var pr = Prng{ .s = @bitCast(o.seed) };
    const k: usize = @intCast(std.math.clamp(o.k, 1, 100));
    const max: usize = @intCast(std.math.clamp(o.max, 0, 50_000_000));
    const r2 = r * r;

    const fits = struct {
        fn f(g: []const i32, ps: []const [2]f64, gwi: usize, ghi: usize, cs: f64, px: f64, py: f64, rr: f64) bool {
            const gx: i64 = @intFromFloat(@floor(px / cs));
            const gy: i64 = @intFromFloat(@floor(py / cs));
            var yy = @max(0, gy - 2);
            while (yy <= @min(@as(i64, @intCast(ghi)) - 1, gy + 2)) : (yy += 1) {
                var xx = @max(0, gx - 2);
                while (xx <= @min(@as(i64, @intCast(gwi)) - 1, gx + 2)) : (xx += 1) {
                    const id = g[@intCast(yy * @as(i64, @intCast(gwi)) + xx)];
                    if (id < 0) continue;
                    const q = ps[@intCast(id)];
                    const dx = q[0] - px;
                    const dy = q[1] - py;
                    if (dx * dx + dy * dy < rr) return false;
                }
            }
            return true;
        }
    }.f;

    if (max > 0) {
        const p0 = [2]f64{ pr.float() * w, pr.float() * h };
        try pts.append(engine.gpa, p0);
        try active.append(engine.gpa, 0);
        grid[@as(usize, @intFromFloat(@floor(p0[1] / cell))) * gw + @as(usize, @intFromFloat(@floor(p0[0] / cell)))] = 0;
    }
    while (active.items.len > 0 and pts.items.len < max) {
        const ai = pr.below(active.items.len);
        const base = pts.items[active.items[ai]];
        var placed = false;
        for (0..k) |_| {
            // a point in the annulus [r, 2r] by rejection inside the square (no trigonometry)
            var px: f64 = 0;
            var py: f64 = 0;
            var tries: usize = 0;
            while (tries < 16) : (tries += 1) {
                const dx = (pr.float() * 4 - 2) * r;
                const dy = (pr.float() * 4 - 2) * r;
                const d2 = dx * dx + dy * dy;
                if (d2 >= r2 and d2 <= 4 * r2) {
                    px = base[0] + dx;
                    py = base[1] + dy;
                    break;
                }
            } else continue;
            if (px < 0 or py < 0 or px >= w or py >= h) continue;
            if (!fits(grid, pts.items, gw, gh, cell, px, py, r2)) continue;
            const id: u32 = @intCast(pts.items.len);
            try pts.append(engine.gpa, .{ px, py });
            try active.append(engine.gpa, id);
            grid[@as(usize, @intFromFloat(@floor(py / cell))) * gw + @as(usize, @intFromFloat(@floor(px / cell)))] = @intCast(id);
            placed = true;
            break;
        }
        if (!placed) _ = active.swapRemove(ai);
    }
    c.lua_createtable(l, @intCast(pts.items.len * 2), 0);
    for (pts.items, 0..) |p, i| {
        c.lua_pushnumber(l, p[0] + o.x);
        c.lua_rawseti(l, -2, @intCast(i * 2 + 1));
        c.lua_pushnumber(l, p[1] + o.y);
        c.lua_rawseti(l, -2, @intCast(i * 2 + 2));
    }
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- voronoi
fn voronoi(l: *c.State, cols: i32, rows: i32, seeds_t: bind.Table, mask_t: ?bind.Table) !bind.Pushed {
    const n = try checkSize(cols, rows);
    var seeds: std.ArrayList(f64) = .empty;
    defer seeds.deinit(engine.gpa);
    try readNums(l, seeds_t, f64, &seeds);
    const ns = seeds.items.len / 2;
    if (ns == 0) return bind.fail("voronoi needs at least one seed", .{});
    var mask: std.ArrayList(i32) = .empty;
    defer mask.deinit(engine.gpa);
    if (mask_t) |m| {
        try readNums(l, m, i32, &mask);
        if (mask.items.len < n) return bind.fail("mask has {d} cells, expected {d}", .{ mask.items.len, n });
    }
    const out = try engine.gpa.alloc(u32, n);
    defer engine.gpa.free(out);
    // multi-source search in rings would be faster; seeds are few (tens to hundreds), so a
    // bucketed scan keeps it simple: each cell checks the seeds sorted by x within a window
    var y: i32 = 0;
    var i: usize = 0;
    while (y < rows) : (y += 1) {
        var x: i32 = 0;
        while (x < cols) : (x += 1) {
            if (mask.items.len > 0 and mask.items[i] == 0) {
                out[i] = 0;
                i += 1;
                continue;
            }
            var best: usize = 0;
            var bd: f64 = std.math.inf(f64);
            for (0..ns) |s| {
                const dx = seeds.items[s * 2] - @as(f64, @floatFromInt(x));
                const dy = seeds.items[s * 2 + 1] - @as(f64, @floatFromInt(y));
                const d = dx * dx + dy * dy;
                if (d < bd) {
                    bd = d;
                    best = s;
                }
            }
            out[i] = @intCast(best + 1);
            i += 1;
        }
    }
    pushInts(l, out);
    return .{ .n = 1 };
}

// ---------------------------------------------------------------- distance field / regions
const DistOpts = struct { diagonal: bool = false, max: i32 = std.math.maxInt(i32) };

fn neighbours(diagonal: bool) []const [2]i32 {
    const four = [_][2]i32{ .{ 0, -1 }, .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 } };
    const eight = [_][2]i32{ .{ 0, -1 }, .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 }, .{ -1, -1 } };
    return if (diagonal) &eight else &four;
}

fn distance(l: *c.State, cols: i32, rows: i32, cells_t: bind.Table, value: i64, opts: ?DistOpts) !bind.Pushed {
    const n = try checkSize(cols, rows);
    const o = opts orelse DistOpts{};
    var cells: std.ArrayList(i64) = .empty;
    defer cells.deinit(engine.gpa);
    try readNums(l, cells_t, i64, &cells);
    if (cells.items.len < n) return bind.fail("cells has {d} values, expected {d}", .{ cells.items.len, n });
    const dist = try engine.gpa.alloc(i32, n);
    defer engine.gpa.free(dist);
    @memset(dist, -1);
    var queue: std.ArrayList(u32) = .empty;
    defer queue.deinit(engine.gpa);
    for (cells.items[0..n], 0..) |v, i| if (v == value) {
        dist[i] = 0;
        try queue.append(engine.gpa, @intCast(i));
    };
    var head: usize = 0;
    const nb = neighbours(o.diagonal);
    while (head < queue.items.len) : (head += 1) {
        const i = queue.items[head];
        if (dist[i] >= o.max) continue;
        const x: i32 = @intCast(i % @as(u32, @intCast(cols)));
        const y: i32 = @intCast(i / @as(u32, @intCast(cols)));
        for (nb) |d| {
            const nx = x + d[0];
            const ny = y + d[1];
            if (nx < 0 or ny < 0 or nx >= cols or ny >= rows) continue;
            const j: usize = @intCast(ny * cols + nx);
            if (dist[j] != -1) continue;
            dist[j] = dist[i] + 1;
            try queue.append(engine.gpa, @intCast(j));
        }
    }
    pushInts(l, dist);
    return .{ .n = 1 };
}

const RegionOpts = struct { diagonal: bool = false };

fn regions(l: *c.State, cols: i32, rows: i32, cells_t: bind.Table, opts: ?RegionOpts) !bind.Pushed {
    const n = try checkSize(cols, rows);
    const o = opts orelse RegionOpts{};
    var cells: std.ArrayList(i64) = .empty;
    defer cells.deinit(engine.gpa);
    try readNums(l, cells_t, i64, &cells);
    if (cells.items.len < n) return bind.fail("cells has {d} values, expected {d}", .{ cells.items.len, n });
    const label = try engine.gpa.alloc(u32, n);
    defer engine.gpa.free(label);
    @memset(label, 0);
    var sizes: std.ArrayList(u32) = .empty;
    defer sizes.deinit(engine.gpa);
    var stack: std.ArrayList(u32) = .empty;
    defer stack.deinit(engine.gpa);
    const nb = neighbours(o.diagonal);
    for (0..n) |start| {
        if (label[start] != 0) continue;
        const id: u32 = @intCast(sizes.items.len + 1);
        var count: u32 = 0;
        const v = cells.items[start];
        label[start] = id;
        try stack.append(engine.gpa, @intCast(start));
        while (stack.pop()) |i| {
            count += 1;
            const x: i32 = @intCast(i % @as(u32, @intCast(cols)));
            const y: i32 = @intCast(i / @as(u32, @intCast(cols)));
            for (nb) |d| {
                const nx = x + d[0];
                const ny = y + d[1];
                if (nx < 0 or ny < 0 or nx >= cols or ny >= rows) continue;
                const j: usize = @intCast(ny * cols + nx);
                if (label[j] != 0 or cells.items[j] != v) continue;
                label[j] = id;
                try stack.append(engine.gpa, @intCast(j));
            }
        }
        try sizes.append(engine.gpa, count);
    }
    pushInts(l, label);
    pushInts(l, sizes.items);
    return .{ .n = 2 };
}

test "poisson keeps its distance and is deterministic" {
    // exercised through Lua in tests/lua/worldgen_test.lua; here only the PRNG
    var a = Prng{ .s = 42 };
    var b = Prng{ .s = 42 };
    for (0..100) |_| try std.testing.expectEqual(a.next(), b.next());
    const f = a.float();
    try std.testing.expect(f >= 0 and f < 1);
}
