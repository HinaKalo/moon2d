//! moon.rng — seedable random streams (xoshiro256**) whose state can be saved and restored, and
//! coherent noise (Perlin) for procedural generation. Separate streams per purpose (loot, AI, map)
//! keep gameplay deterministic even when one system draws more numbers than before.
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const detmath = @import("../core/detmath.zig");

pub const lua_name = "rng";
pub const lua_types = .{Rng};

pub const Rng = struct {
    pub const lua_meta = "moon.Rng";
    s: [4]u64,

    pub const lua_methods = .{
        .int = int,
        .float = float,
        .chance = chance,
        .normal = normal,
        .pick = pick,
        .shuffle = shuffle,
        .weighted = weighted,
        .state = state,
        .set_state = setState,
        .clone = clone,
    };
    pub const lua_docs = .{
        .int = .{ "a: integer, b?: integer", "integer", "Uniform integer in [a, b] (or [1, a] with one argument)." },
        .float = .{ "a?: number, b?: number", "number", "Uniform float in [0, 1), [0, a) or [a, b)." },
        .chance = .{ "p: number", "boolean", "True with probability p." },
        .normal = .{ "mean?: number, sd?: number", "number", "Normally distributed value." },
        .pick = .{ "list: any[]", "any", "Random element of a list (nil if empty)." },
        .shuffle = .{ "list: any[]", "any[]", "Shuffle a list in place and return it." },
        .weighted = .{ "weights: table<any, number>", "any", "Pick a key with probability proportional to its weight." },
        .state = .{ "", "string", "Serialized state (hex) for saves." },
        .set_state = .{ "s: string", "", "Restore a state from `state()`." },
        .clone = .{ "", "moon.Rng", "Independent copy with the same state." },
    };

    pub fn init(seed: u64) Rng {
        var sm = seed;
        var r: Rng = .{ .s = undefined };
        for (&r.s) |*x| x.* = splitmix(&sm);
        return r;
    }

    fn splitmix(x: *u64) u64 {
        x.* +%= 0x9E3779B97F4A7C15;
        var z = x.*;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }

    pub fn next(self: *Rng) u64 {
        const result = std.math.rotl(u64, self.s[1] *% 5, 7) *% 9;
        const t = self.s[1] << 17;
        self.s[2] ^= self.s[0];
        self.s[3] ^= self.s[1];
        self.s[1] ^= self.s[2];
        self.s[0] ^= self.s[3];
        self.s[2] ^= t;
        self.s[3] = std.math.rotl(u64, self.s[3], 45);
        return result;
    }

    pub fn unit(self: *Rng) f64 {
        return @as(f64, @floatFromInt(self.next() >> 11)) * (1.0 / 9007199254740992.0);
    }

    pub fn range(self: *Rng, lo: i64, hi: i64) i64 {
        if (hi <= lo) return lo;
        const span: u64 = @intCast(hi - lo + 1);
        // rejection sampling for an unbiased result
        const limit = std.math.maxInt(u64) - (std.math.maxInt(u64) % span);
        var v = self.next();
        while (v >= limit) v = self.next();
        return lo + @as(i64, @intCast(v % span));
    }

    fn int(self: *Rng, a: i64, b: ?i64) i64 {
        if (b) |hi| return self.range(@min(a, hi), @max(a, hi));
        return self.range(1, a);
    }
    fn float(self: *Rng, a: ?f64, b: ?f64) f64 {
        const u = self.unit();
        if (a == null) return u;
        if (b == null) return u * a.?;
        return a.? + u * (b.? - a.?);
    }
    fn chance(self: *Rng, p: f64) bool {
        return self.unit() < p;
    }
    fn normal(self: *Rng, mean: ?f64, sd: ?f64) f64 {
        const u_1 = @max(self.unit(), 1e-300);
        const u_2 = self.unit();
        // detmath: the same value on desktop and web (replays, rollback)
        const z = @sqrt(-2 * detmath.log(u_1)) * detmath.cos(std.math.tau * u_2);
        return (mean orelse 0) + z * (sd orelse 1);
    }
    fn pick(l: *c.State, self: *Rng, t: bind.Table) bind.Pushed {
        const n: i64 = @intCast(c.lua_rawlen(l, t.idx));
        if (n == 0) {
            c.lua_pushnil(l);
            return .{ .n = 1 };
        }
        _ = c.lua_rawgeti(l, t.idx, self.range(1, n));
        return .{ .n = 1 };
    }
    fn shuffle(l: *c.State, self: *Rng, t: bind.Table) bind.Pushed {
        var i: i64 = @intCast(c.lua_rawlen(l, t.idx));
        while (i > 1) : (i -= 1) {
            const j = self.range(1, i);
            _ = c.lua_rawgeti(l, t.idx, i);
            _ = c.lua_rawgeti(l, t.idx, j);
            c.lua_rawseti(l, t.idx, i);
            c.lua_rawseti(l, t.idx, j);
        }
        c.lua_pushvalue(l, t.idx);
        return .{ .n = 1 };
    }
    fn weighted(l: *c.State, self: *Rng, t: bind.Table) !bind.Pushed {
        // deterministic order: iterate twice, the order of `next` is stable for an unmodified table
        var total: f64 = 0;
        c.lua_pushnil(l);
        while (c.lua_next(l, t.idx) != 0) {
            total += @max(0, c.lua_tonumberx(l, -1, null));
            c.lua_pop(l, 1);
        }
        if (total <= 0) return bind.fail("weights must contain a positive number", .{});
        var target = self.unit() * total;
        c.lua_pushnil(l);
        while (c.lua_next(l, t.idx) != 0) {
            target -= @max(0, c.lua_tonumberx(l, -1, null));
            c.lua_pop(l, 1);
            if (target < 0) return .{ .n = 1 }; // key left on the stack
        }
        c.lua_pushnil(l);
        return .{ .n = 1 };
    }
    pub fn stateHex(self: *const Rng) [64]u8 {
        var out: [64]u8 = undefined;
        for (self.s, 0..) |v, i| _ = std.fmt.bufPrint(out[i * 16 ..][0..16], "{x:0>16}", .{v}) catch unreachable;
        return out;
    }
    fn state(l: *c.State, self: *Rng) bind.Pushed {
        const hex = self.stateHex();
        bind.pushStr(l, &hex);
        return .{ .n = 1 };
    }
    fn setState(self: *Rng, s: []const u8) !void {
        if (s.len != 64) return bind.fail("state must be 64 hex characters", .{});
        for (0..4) |i| self.s[i] = std.fmt.parseInt(u64, s[i * 16 ..][0..16], 16) catch return bind.fail("invalid state", .{});
    }
    fn clone(self: *Rng) Rng {
        return self.*;
    }
};

// ---------------------------------------------------------------- Perlin noise (improved, 2D/3D)
const perm = blk: {
    // Ken Perlin's reference permutation
    const p = [256]u8{ 151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225, 140, 36, 103, 30, 69, 142, 8, 99, 37, 240, 21, 10, 23, 190, 6, 148, 247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32, 57, 177, 33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175, 74, 165, 71, 134, 139, 48, 27, 166, 77, 146, 158, 231, 83, 111, 229, 122, 60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143, 54, 65, 25, 63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169, 200, 196, 135, 130, 116, 188, 159, 86, 164, 100, 109, 198, 173, 186, 3, 64, 52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212, 207, 206, 59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213, 119, 248, 152, 2, 44, 154, 163, 70, 221, 153, 101, 155, 167, 43, 172, 9, 129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104, 218, 246, 97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241, 81, 51, 145, 235, 249, 14, 239, 107, 49, 192, 214, 31, 181, 199, 106, 157, 184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93, 222, 114, 67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180 };
    var out: [512]u8 = undefined;
    for (0..512) |i| out[i] = p[i & 255];
    break :blk out;
};

fn fade(t: f64) f64 {
    return t * t * t * (t * (t * 6 - 15) + 10);
}

fn grad(hash: u8, x: f64, y: f64, z: f64) f64 {
    const h = hash & 15;
    const u = if (h < 8) x else y;
    const v = if (h < 4) y else if (h == 12 or h == 14) x else z;
    return (if (h & 1 == 0) u else -u) + (if (h & 2 == 0) v else -v);
}

pub fn perlin(x_in: f64, y_in: f64, z_in: f64) f64 {
    const xf = @floor(x_in);
    const yf = @floor(y_in);
    const zf = @floor(z_in);
    const X: usize = @intCast(@as(i64, @intFromFloat(xf)) & 255);
    const Y: usize = @intCast(@as(i64, @intFromFloat(yf)) & 255);
    const Z: usize = @intCast(@as(i64, @intFromFloat(zf)) & 255);
    const x = x_in - xf;
    const y = y_in - yf;
    const z = z_in - zf;
    const u = fade(x);
    const v = fade(y);
    const w = fade(z);
    const A = @as(usize, perm[X]) + Y;
    const AA = @as(usize, perm[A]) + Z;
    const AB = @as(usize, perm[A + 1]) + Z;
    const B = @as(usize, perm[X + 1]) + Y;
    const BA = @as(usize, perm[B]) + Z;
    const BB = @as(usize, perm[B + 1]) + Z;
    const lerp = std.math.lerp;
    return lerp(
        lerp(lerp(grad(perm[AA], x, y, z), grad(perm[BA], x - 1, y, z), u), lerp(grad(perm[AB], x, y - 1, z), grad(perm[BB], x - 1, y - 1, z), u), v),
        lerp(lerp(grad(perm[AA + 1], x, y, z - 1), grad(perm[BA + 1], x - 1, y, z - 1), u), lerp(grad(perm[AB + 1], x, y - 1, z - 1), grad(perm[BB + 1], x - 1, y - 1, z - 1), u), v),
        w,
    );
}

// ---------------------------------------------------------------- Lua API
/// One default stream per VM thread (server rooms run their own VMs).
threadlocal var default_rng: Rng = Rng.init(0);

pub const lua_api = .{
    .new = new,
    .noise = noise,
    .fbm = fbm,
    .int = defInt,
    .float = defFloat,
    .chance = defChance,
    .seed = seedDefault,
    .hash = hashValues,
};

pub const lua_docs = .{
    .new = .{ "seed?: integer", "moon.Rng", "New random stream (default seed: the game seed, see moon.seed)." },
    .noise = .{ "x: number, y?: number, z?: number", "number", "Perlin noise in about -1..1." },
    .fbm = .{ "x: number, y: number, octaves?: integer, lacunarity?: number, gain?: number", "number", "Fractal (layered) noise." },
    .int = .{ "a: integer, b?: integer", "integer", "Integer from the default stream." },
    .float = .{ "a?: number, b?: number", "number", "Float from the default stream." },
    .chance = .{ "p: number", "boolean", "Bernoulli trial on the default stream." },
    .seed = .{ "seed: integer", "", "Reseed the default stream." },
    .hash = .{ "...: any", "integer", "Stable 64-bit hash of numbers/strings/booleans (for replay state checks and seeding)." },
};

pub fn luaOpen(l: *c.State) void {
    _ = l;
}

fn new(l: *c.State, seed: ?i64) Rng {
    const s = seed orelse blk: {
        _ = c.lua_getglobal(l, "moon");
        _ = c.lua_getfield(l, -1, "seed");
        const v = c.lua_tointegerx(l, -1, null);
        c.lua_pop(l, 2);
        break :blk v;
    };
    return Rng.init(@bitCast(s));
}

fn noise(x: f64, y: ?f64, z: ?f64) f64 {
    return perlin(x, y orelse 0.5, z orelse 0.5);
}

fn fbm(x: f64, y: f64, octaves: ?i32, lacunarity: ?f64, gain: ?f64) f64 {
    var sum: f64 = 0;
    var amp: f64 = 1;
    var freq: f64 = 1;
    var norm: f64 = 0;
    const n: usize = @intCast(std.math.clamp(octaves orelse 4, 1, 12));
    for (0..n) |i| {
        sum += amp * perlin(x * freq, y * freq, @as(f64, @floatFromInt(i)) * 17.13);
        norm += amp;
        amp *= gain orelse 0.5;
        freq *= lacunarity orelse 2;
    }
    return sum / norm;
}

fn defInt(a: i64, b: ?i64) i64 {
    return Rng.int(&default_rng, a, b);
}
fn defFloat(a: ?f64, b: ?f64) f64 {
    return Rng.float(&default_rng, a, b);
}
fn defChance(p: f64) bool {
    return default_rng.unit() < p;
}
fn seedDefault(s: i64) void {
    default_rng = Rng.init(@bitCast(s));
}

fn hashValues(l: *c.State, rest: bind.Rest) i64 {
    var h = std.hash.Wyhash.init(0);
    var i: c_int = 0;
    while (i < rest.count) : (i += 1) {
        const idx = rest.first + i;
        switch (c.lua_type(l, idx)) {
            c.TNUMBER => {
                if (c.lua_isinteger(l, idx) != 0) {
                    const v = c.lua_tointegerx(l, idx, null);
                    h.update(std.mem.asBytes(&v));
                } else {
                    // quantize floats so tiny platform differences in printing don't matter
                    const v: i64 = @intFromFloat(@round(c.lua_tonumberx(l, idx, null) * 1000));
                    h.update(std.mem.asBytes(&v));
                }
            },
            c.TSTRING => h.update(bind.toStr(l, idx).?),
            c.TBOOLEAN => h.update(if (c.lua_toboolean(l, idx) != 0) "T" else "F"),
            else => h.update("?"),
        }
    }
    return @bitCast(h.final());
}

/// Called by app once the game seed is known.
pub fn seedFrom(seed: i64) void {
    default_rng = Rng.init(@bitCast(seed));
}

test "rng determinism and range" {
    var a = Rng.init(42);
    var b = Rng.init(42);
    for (0..100) |_| try std.testing.expectEqual(a.next(), b.next());
    for (0..1000) |_| {
        const v = a.range(3, 7);
        try std.testing.expect(v >= 3 and v <= 7);
    }
    const st = a.stateHex();
    var d = Rng.init(1);
    try d.setState(&st);
    try std.testing.expectEqual(a.next(), d.next());
}

test "perlin is smooth and bounded" {
    var y: f64 = 0;
    while (y < 4) : (y += 0.37) {
        var x: f64 = 0;
        while (x < 4) : (x += 0.29) {
            const v = perlin(x, y, 0.5);
            try std.testing.expect(v >= -1.1 and v <= 1.1);
        }
    }
    try std.testing.expectApproxEqAbs(@as(f64, 0), perlin(1, 2, 3), 1e-9); // zero at lattice points
}
