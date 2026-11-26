//! moon.fx — particle emitters (simulated and drawn in Zig) and a 2D light layer with hard shadows
//! from rectangular occluders.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const gfx = @import("gfx.zig");
const rng_mod = @import("rng.zig");

pub const lua_name = "fx";
pub const lua_types = .{ Emitter, Lights };

const Vec2 = bind.Vec2;
const Color = bind.Color;

// ================================================================ particles
pub const Shape = enum { circle, rect, image };
pub const Blend = enum { alpha, add };

/// Ranges are {min, max} pairs (read from Lua as {a, b}).
pub const ParticleDef = struct {
    max: i32 = 512,
    rate: f32 = 0,
    life: Vec2 = .{ .x = 0.5, .y = 1.0 },
    speed: Vec2 = .{ .x = 20, .y = 60 },
    angle: f32 = -std.math.pi / 2.0,
    spread: f32 = std.math.tau,
    gravity: Vec2 = .{ .x = 0, .y = 0 },
    damping: f32 = 0,
    size: Vec2 = .{ .x = 3, .y = 0 },
    spin: Vec2 = .{ .x = 0, .y = 0 },
    area: Vec2 = .{ .x = 0, .y = 0 },
    shape: Shape = .circle,
    blend: Blend = .alpha,
    rotate_to_velocity: bool = false,
    quad: ?bind.Rect = null,
    seed: ?i64 = null,
};

const Particle = struct {
    x: f32,
    y: f32,
    vx: f32,
    vy: f32,
    age: f32,
    life: f32,
    rot: f32,
    spin: f32,
    size_mul: f32,
};

const max_colors = 8;

const EmitterData = struct {
    def: ParticleDef = .{},
    colors: [max_colors]Color = @splat(rl.Color.white),
    n_colors: usize = 1,
    particles: std.ArrayList(Particle) = .empty,
    x: f32 = 0,
    y: f32 = 0,
    acc: f32 = 0,
    running: bool = false,
    rng: rng_mod.Rng = rng_mod.Rng.init(1),
    tex_slot: ?u32 = null,

    fn deinit(self: *EmitterData) void {
        self.particles.deinit(engine.gpa);
        if (self.tex_slot) |s| gfx.releaseTexture(s);
    }

    fn rand(self: *EmitterData, r: Vec2) f32 {
        return r.x + @as(f32, @floatCast(self.rng.unit())) * (r.y - r.x);
    }

    fn spawn(self: *EmitterData, n: usize, x: f32, y: f32) void {
        self.spawnDir(n, x, y, self.def.angle, self.def.spread);
    }

    fn spawnDir(self: *EmitterData, n: usize, x: f32, y: f32, angle: f32, spread: f32) void {
        const d = &self.def;
        for (0..n) |_| {
            if (self.particles.items.len >= @as(usize, @intCast(@max(1, d.max)))) return;
            const a = angle + (@as(f32, @floatCast(self.rng.unit())) - 0.5) * spread;
            const sp = self.rand(d.speed);
            self.particles.append(engine.gpa, .{
                .x = x + (@as(f32, @floatCast(self.rng.unit())) - 0.5) * d.area.x,
                .y = y + (@as(f32, @floatCast(self.rng.unit())) - 0.5) * d.area.y,
                .vx = @cos(a) * sp,
                .vy = @sin(a) * sp,
                .age = 0,
                .life = @max(0.01, self.rand(d.life)),
                .rot = if (d.rotate_to_velocity) a else @as(f32, @floatCast(self.rng.unit())) * std.math.tau,
                .spin = self.rand(d.spin),
                .size_mul = 1,
            }) catch return;
        }
    }

    fn update(self: *EmitterData, dt: f32) void {
        const d = &self.def;
        if (self.running and d.rate > 0) {
            self.acc += d.rate * dt;
            const n: usize = @intFromFloat(@floor(self.acc));
            self.acc -= @floatFromInt(n);
            self.spawn(n, self.x, self.y);
        }
        const damp = std.math.clamp(1 - d.damping * dt, 0, 1);
        var i: usize = 0;
        while (i < self.particles.items.len) {
            var p = &self.particles.items[i];
            p.age += dt;
            if (p.age >= p.life) {
                _ = self.particles.swapRemove(i);
                continue;
            }
            p.vx = (p.vx + d.gravity.x * dt) * damp;
            p.vy = (p.vy + d.gravity.y * dt) * damp;
            p.x += p.vx * dt;
            p.y += p.vy * dt;
            if (d.rotate_to_velocity) p.rot = std.math.atan2(p.vy, p.vx) else p.rot += p.spin * dt;
            i += 1;
        }
    }

    fn colorAt(self: *const EmitterData, t: f32) Color {
        if (self.n_colors <= 1) return self.colors[0];
        const f = std.math.clamp(t, 0, 1) * @as(f32, @floatFromInt(self.n_colors - 1));
        const i: usize = @min(@as(usize, @intFromFloat(@floor(f))), self.n_colors - 2);
        const k = f - @as(f32, @floatFromInt(i));
        const a = self.colors[i];
        const b = self.colors[i + 1];
        return .{
            .r = lerpU8(a.r, b.r, k),
            .g = lerpU8(a.g, b.g, k),
            .b = lerpU8(a.b, b.b, k),
            .a = lerpU8(a.a, b.a, k),
        };
    }

    fn draw(self: *EmitterData, tint: Color) void {
        if (!engine.canDraw()) return;
        const d = &self.def;
        if (d.blend == .add) rl.beginBlendMode(.additive);
        defer if (d.blend == .add) rl.endBlendMode();
        for (self.particles.items) |p| {
            const t = p.age / p.life;
            const sz = d.size.x + (d.size.y - d.size.x) * t;
            if (sz <= 0) continue;
            var col = self.colorAt(t);
            col.r = mulU8(col.r, tint.r);
            col.g = mulU8(col.g, tint.g);
            col.b = mulU8(col.b, tint.b);
            col.a = mulU8(col.a, tint.a);
            switch (d.shape) {
                .circle => rl.drawCircleV(.{ .x = p.x, .y = p.y }, sz / 2, col),
                .rect => rl.drawRectanglePro(.{ .x = p.x, .y = p.y, .width = sz, .height = sz }, .{ .x = sz / 2, .y = sz / 2 }, std.math.radiansToDegrees(p.rot), col),
                .image => {
                    const slot = self.tex_slot orelse continue;
                    const tx = gfx.tex(slot);
                    const src = d.quad orelse bind.Rect{ .x = 0, .y = 0, .width = @floatFromInt(tx.w), .height = @floatFromInt(tx.h) };
                    const s = sz / @max(1, @max(src.width, src.height));
                    gfx.drawTex(tx, src, p.x, p.y, p.rot, s, s, src.width / 2, src.height / 2, col);
                },
            }
        }
    }
};

fn lerpU8(a: u8, b: u8, k: f32) u8 {
    return @intFromFloat(std.math.clamp(@as(f32, @floatFromInt(a)) + (@as(f32, @floatFromInt(b)) - @as(f32, @floatFromInt(a))) * k, 0, 255));
}
fn mulU8(a: u8, b: u8) u8 {
    return @intCast((@as(u16, a) * @as(u16, b) + 127) / 255);
}

fn applyDef(l: *c.State, e: *EmitterData, idx: c_int) void {
    e.def = bind.getStruct(l, ParticleDef, idx);
    if (e.def.seed) |s| e.rng = rng_mod.Rng.init(@bitCast(s));
    // colors: list of colors (gradient over lifetime)
    _ = c.lua_getfield(l, idx, "colors");
    if (c.lua_type(l, -1) == c.TTABLE) {
        const n = @min(max_colors, @as(usize, @intCast(c.lua_rawlen(l, -1))));
        for (0..n) |i| {
            _ = c.lua_rawgeti(l, -1, @intCast(i + 1));
            e.colors[i] = bind.toColor(l, -1) orelse rl.Color.white;
            c.lua_pop(l, 1);
        }
        e.n_colors = @max(1, n);
    } else if (c.lua_type(l, -1) != c.TNIL) {
        e.colors[0] = bind.toColor(l, -1) orelse rl.Color.white;
        e.n_colors = 1;
    }
    c.lua_pop(l, 1);
    _ = c.lua_getfield(l, idx, "color");
    if (c.lua_type(l, -1) != c.TNIL) {
        e.colors[0] = bind.toColor(l, -1) orelse rl.Color.white;
        e.n_colors = 1;
    }
    c.lua_pop(l, 1);
    // image
    _ = c.lua_getfield(l, idx, "image");
    if (bind.testUser(l, gfx.Image, -1)) |img| {
        if (e.tex_slot) |s| gfx.releaseTexture(s);
        gfx.retainTexture(img.slot);
        e.tex_slot = img.slot;
        e.def.shape = .image;
    }
    c.lua_pop(l, 1);
}

pub const Emitter = struct {
    pub const lua_meta = "moon.Emitter";
    data: *EmitterData,

    pub const lua_methods = .{
        .emit = emit,
        .update = update,
        .draw = draw,
        .move_to = moveTo,
        .start = start,
        .stop = stop,
        .count = count,
        .clear = clear,
        .set = set,
        .running = running,
    };
    pub const lua_docs = .{
        .emit = .{ "n: integer, x?: number, y?: number, angle?: number, spread?: number", "", "Spawn a burst of n particles (at the emitter position by default); angle/spread override the emitter's direction for this burst only." },
        .update = .{ "dt: number", "", "Advance the simulation (spawns continuously while started)." },
        .draw = .{ "", "", "Draw particles (tinted by the current color)." },
        .move_to = .{ "x: number, y: number", "", "Move the emitter (new particles spawn here)." },
        .start = .{ "rate?: number", "", "Emit continuously at `rate` particles per second." },
        .stop = .{ "", "", "Stop continuous emission (live particles finish)." },
        .count = .{ "", "integer", "Live particles." },
        .clear = .{ "", "", "Remove all particles." },
        .set = .{ "def: table", "", "Replace the parameters (same fields as moon.fx.particles)." },
        .running = .{ "", "boolean", "Emitting continuously." },
    };

    fn emit(self: *Emitter, n: i32, x: ?f32, y: ?f32, angle: ?f32, spread: ?f32) void {
        self.data.spawnDir(@intCast(@max(0, n)), x orelse self.data.x, y orelse self.data.y, angle orelse self.data.def.angle, spread orelse self.data.def.spread);
    }
    fn update(self: *Emitter, dt: f32) void {
        self.data.update(dt);
    }
    fn draw(self: *Emitter) void {
        self.data.draw(gfx.currentColor());
    }
    fn moveTo(self: *Emitter, x: f32, y: f32) void {
        self.data.x = x;
        self.data.y = y;
    }
    fn start(self: *Emitter, rate: ?f32) void {
        if (rate) |r| self.data.def.rate = r;
        self.data.running = true;
    }
    fn stop(self: *Emitter) void {
        self.data.running = false;
    }
    fn count(self: *Emitter) usize {
        return self.data.particles.items.len;
    }
    fn clear(self: *Emitter) void {
        self.data.particles.clearRetainingCapacity();
    }
    fn set(l: *c.State, self: *Emitter, def: bind.Table) void {
        applyDef(l, self.data, def.idx);
    }
    fn running(self: *Emitter) bool {
        return self.data.running;
    }
    pub fn luaGc(self: *Emitter) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ lights
const Light = struct { x: f32, y: f32, radius: f32, color: Color, intensity: f32, on: bool = true, alive: bool = true };

const LightsData = struct {
    ambient: Color = .{ .r = 20, .g = 20, .b = 40, .a = 255 },
    lights: std.ArrayList(Light) = .empty,
    occluders: std.ArrayList(bind.Rect) = .empty,
    acc_slot: ?u32 = null,
    tmp_slot: ?u32 = null,

    fn deinit(self: *LightsData) void {
        self.lights.deinit(engine.gpa);
        self.occluders.deinit(engine.gpa);
        if (self.acc_slot) |s| gfx.releaseTexture(s);
        if (self.tmp_slot) |s| gfx.releaseTexture(s);
    }
};

var glow: ?rl.Texture2D = null;

fn glowTexture() rl.Texture2D {
    if (glow) |g| return g;
    const n = 256;
    var img = rl.genImageColor(n, n, rl.Color.blank);
    const px: [*]u8 = @ptrCast(img.data);
    for (0..n) |y| for (0..n) |x| {
        const dx = (@as(f32, @floatFromInt(x)) + 0.5) / (n / 2) - 1;
        const dy = (@as(f32, @floatFromInt(y)) + 0.5) / (n / 2) - 1;
        const d = @min(1, @sqrt(dx * dx + dy * dy));
        const v = (1 - d) * (1 - d);
        const o = (y * n + x) * 4;
        const b: u8 = @intFromFloat(v * 255);
        px[o] = b;
        px[o + 1] = b;
        px[o + 2] = b;
        px[o + 3] = 255;
    };
    img.format = .uncompressed_r8g8b8a8;
    glow = rl.loadTextureFromImage(img) catch null;
    rl.setTextureFilter(glow.?, .bilinear);
    rl.unloadImage(img);
    return glow.?;
}

fn shadowQuad(lx: f32, ly: f32, ax: f32, ay: f32, bx: f32, by: f32, far: f32) void {
    const dax = ax - lx;
    const day = ay - ly;
    const dbx = bx - lx;
    const dby = by - ly;
    const la = @max(1e-3, @sqrt(dax * dax + day * day));
    const lb = @max(1e-3, @sqrt(dbx * dbx + dby * dby));
    const pa: rl.Vector2 = .{ .x = ax + dax / la * far, .y = ay + day / la * far };
    const pb: rl.Vector2 = .{ .x = bx + dbx / lb * far, .y = by + dby / lb * far };
    tri(.{ .x = ax, .y = ay }, .{ .x = bx, .y = by }, pb);
    tri(.{ .x = ax, .y = ay }, pb, pa);
}

fn tri(a: rl.Vector2, b: rl.Vector2, cpt: rl.Vector2) void {
    // raylib culls one winding; order counter-clockwise on screen
    const cross = (b.x - a.x) * (cpt.y - a.y) - (b.y - a.y) * (cpt.x - a.x);
    if (cross > 0) rl.drawTriangle(a, cpt, b, rl.Color.black) else rl.drawTriangle(a, b, cpt, rl.Color.black);
}

pub const Lights = struct {
    pub const lua_meta = "moon.Lights";
    data: *LightsData,

    pub const lua_methods = .{
        .add = add,
        .set = set,
        .remove = remove,
        .clear = clear,
        .occluder = occluder,
        .clear_occluders = clearOccluders,
        .set_ambient = setAmbient,
        .draw = draw,
    };
    pub const lua_docs = .{
        .add = .{ "light: {x: number, y: number, radius?: number, color?: color, intensity?: number}", "integer", "Add a point light; returns its id." },
        .set = .{ "id: integer, fields: {x?: number, y?: number, radius?: number, color?: color, intensity?: number, on?: boolean}", "", "Update a light." },
        .remove = .{ "id: integer", "", "Remove a light." },
        .clear = .{ "", "", "Remove all lights." },
        .occluder = .{ "x: number, y: number, w: number, h: number", "", "Add a rectangle that casts shadows (cleared with clear_occluders)." },
        .clear_occluders = .{ "", "", "Remove all occluders (re-add moving ones every frame)." },
        .set_ambient = .{ "c: color", "", "Darkness color where no light reaches." },
        .draw = .{ "ox?: number, oy?: number, zoom?: number", "", "Multiply the lighting over the current target. World point (x, y) maps to (x*zoom + ox, y*zoom + oy) — pass the camera's view (call outside the camera transform)." },
    };

    const LightOpts = struct {
        x: ?f32 = null,
        y: ?f32 = null,
        radius: ?f32 = null,
        color: ?Color = null,
        intensity: ?f32 = null,
        on: ?bool = null,
    };

    fn add(self: *Lights, o: LightOpts) !i64 {
        try self.data.lights.append(engine.gpa, .{
            .x = o.x orelse 0,
            .y = o.y orelse 0,
            .radius = o.radius orelse 64,
            .color = o.color orelse rl.Color.white,
            .intensity = o.intensity orelse 1,
            .on = o.on orelse true,
        });
        return @intCast(self.data.lights.items.len);
    }
    fn get(self: *Lights, id: i64) !*Light {
        if (id < 1 or id > self.data.lights.items.len or !self.data.lights.items[@intCast(id - 1)].alive) return bind.fail("invalid light id {d}", .{id});
        return &self.data.lights.items[@intCast(id - 1)];
    }
    fn set(self: *Lights, id: i64, o: LightOpts) !void {
        const lt = try self.get(id);
        if (o.x) |v| lt.x = v;
        if (o.y) |v| lt.y = v;
        if (o.radius) |v| lt.radius = v;
        if (o.color) |v| lt.color = v;
        if (o.intensity) |v| lt.intensity = v;
        if (o.on) |v| lt.on = v;
    }
    fn remove(self: *Lights, id: i64) !void {
        (try self.get(id)).alive = false;
    }
    fn clear(self: *Lights) void {
        self.data.lights.clearRetainingCapacity();
    }
    fn occluder(self: *Lights, x: f32, y: f32, w: f32, h: f32) !void {
        try self.data.occluders.append(engine.gpa, .{ .x = x, .y = y, .width = w, .height = h });
    }
    fn clearOccluders(self: *Lights) void {
        self.data.occluders.clearRetainingCapacity();
    }
    fn setAmbient(self: *Lights, col: Color) void {
        self.data.ambient = col;
    }

    fn draw(self: *Lights, ox_in: ?f32, oy_in: ?f32, zoom_in: ?f32) !void {
        if (!engine.canDraw()) return;
        const d = self.data;
        const ox = ox_in orelse 0;
        const oy = oy_in orelse 0;
        const zoom = zoom_in orelse 1;
        const w = gfx.virtualW();
        const h = gfx.virtualH();
        if (d.acc_slot == null or gfx.tex(d.acc_slot.?).w != w or gfx.tex(d.acc_slot.?).h != h) {
            if (d.acc_slot) |s| gfx.releaseTexture(s);
            if (d.tmp_slot) |s| gfx.releaseTexture(s);
            d.acc_slot = try gfx.createCanvas(w, h, .linear);
            d.tmp_slot = try gfx.createCanvas(w, h, .linear);
        }
        const g = glowTexture();
        const gsrc: rl.Rectangle = .{ .x = 0, .y = 0, .width = @floatFromInt(g.width), .height = @floatFromInt(g.height) };
        gfx.pushTarget(d.acc_slot.?);
        rl.clearBackground(d.ambient);
        for (d.lights.items) |lt| {
            if (!lt.alive or !lt.on) continue;
            const sx = lt.x * zoom + ox;
            const sy = lt.y * zoom + oy;
            const r = lt.radius * zoom;
            if (sx + r < 0 or sy + r < 0 or sx - r > @as(f32, @floatFromInt(w)) or sy - r > @as(f32, @floatFromInt(h))) continue;
            var col = lt.color;
            const k = std.math.clamp(lt.intensity, 0, 4);
            col.r = @intFromFloat(@min(255, @as(f32, @floatFromInt(col.r)) * k));
            col.g = @intFromFloat(@min(255, @as(f32, @floatFromInt(col.g)) * k));
            col.b = @intFromFloat(@min(255, @as(f32, @floatFromInt(col.b)) * k));
            const dst: rl.Rectangle = .{ .x = sx - r, .y = sy - r, .width = r * 2, .height = r * 2 };
            var shadows = false;
            for (d.occluders.items) |o| {
                if (o.x * zoom + ox < sx + r and (o.x + o.width) * zoom + ox > sx - r and o.y * zoom + oy < sy + r and (o.y + o.height) * zoom + oy > sy - r) {
                    shadows = true;
                    break;
                }
            }
            if (!shadows) {
                rl.beginBlendMode(.additive);
                rl.drawTexturePro(g, gsrc, dst, .{ .x = 0, .y = 0 }, 0, col);
                rl.endBlendMode();
                continue;
            }
            // light with shadows: render into tmp, then add to the accumulation buffer
            gfx.pushTarget(d.tmp_slot.?);
            rl.clearBackground(rl.Color.black);
            rl.beginBlendMode(.additive);
            rl.drawTexturePro(g, gsrc, dst, .{ .x = 0, .y = 0 }, 0, col);
            rl.endBlendMode();
            const far = r * 4;
            for (d.occluders.items) |o| {
                const x0 = o.x * zoom + ox;
                const y0 = o.y * zoom + oy;
                const x1 = (o.x + o.width) * zoom + ox;
                const y1 = (o.y + o.height) * zoom + oy;
                if (x1 < sx - r or x0 > sx + r or y1 < sy - r or y0 > sy + r) continue;
                shadowQuad(sx, sy, x0, y0, x1, y0, far);
                shadowQuad(sx, sy, x1, y0, x1, y1, far);
                shadowQuad(sx, sy, x1, y1, x0, y1, far);
                shadowQuad(sx, sy, x0, y1, x0, y0, far);
            }
            gfx.popTarget();
            rl.beginBlendMode(.additive);
            const tmp = gfx.tex(d.tmp_slot.?);
            gfx.drawTex(tmp, .{ .x = 0, .y = 0, .width = @floatFromInt(w), .height = @floatFromInt(h) }, 0, 0, 0, 1, 1, 0, 0, rl.Color.white);
            rl.endBlendMode();
        }
        gfx.popTarget();
        // multiply over the scene
        rl.beginBlendMode(.multiplied);
        const acc = gfx.tex(d.acc_slot.?);
        gfx.drawTex(acc, .{ .x = 0, .y = 0, .width = @floatFromInt(w), .height = @floatFromInt(h) }, 0, 0, 0, 1, 1, 0, 0, rl.Color.white);
        rl.endBlendMode();
    }

    pub fn luaGc(self: *Lights) void {
        self.data.deinit();
        engine.gpa.destroy(self.data);
    }
};

// ================================================================ module API
pub const lua_api = .{
    .particles = particles,
    .lights = lights,
};

pub const lua_docs = .{
    .particles = .{ "def?: {max?: integer, rate?: number, life?: number[], speed?: number[], angle?: number, spread?: number, gravity?: number[], damping?: number, size?: number[], spin?: number[], area?: number[], colors?: color[], color?: color, shape?: 'circle'|'rect'|'image', image?: moon.Image, quad?: number[], blend?: 'alpha'|'add', rotate_to_velocity?: boolean, seed?: integer}", "moon.Emitter", "Particle emitter. Ranges are {min, max}; size is {start, end}; colors is a gradient over each particle's life." },
    .lights = .{ "opts?: {ambient?: color}", "moon.Lights", "2D light layer: additive point lights, hard shadows from occluder rectangles, multiplied over the scene." },
};

var emitter_counter: i64 = 0;

fn particles(l: *c.State, def: bind.Index) !Emitter {
    const d = try engine.gpa.create(EmitterData);
    d.* = .{};
    if (c.lua_type(l, def.idx) == c.TTABLE) applyDef(l, d, def.idx);
    if (d.def.seed == null) {
        _ = c.lua_getglobal(l, "moon");
        _ = c.lua_getfield(l, -1, "seed");
        emitter_counter += 1;
        d.rng = rng_mod.Rng.init(@bitCast(c.lua_tointegerx(l, -1, null) +% emitter_counter));
        c.lua_pop(l, 2);
    }
    if (d.def.rate > 0) d.running = true;
    return .{ .data = d };
}

const LightsOpts = struct { ambient: ?Color = null };

fn lights(opts: ?LightsOpts) !Lights {
    const d = try engine.gpa.create(LightsData);
    d.* = .{};
    if (opts) |o| if (o.ambient) |a| {
        d.ambient = a;
    };
    return .{ .data = d };
}

pub fn onLuaReload() void {
    emitter_counter = 0;
}

pub fn shutdown() void {
    emitter_counter = 0;
    if (glow) |g| if (engine.canDraw()) rl.unloadTexture(g);
    glow = null;
}

test "emitter spawns and expires" {
    var e: EmitterData = .{};
    defer e.deinit();
    e.def.life = .{ .x = 0.1, .y = 0.1 };
    e.spawn(10, 0, 0);
    try std.testing.expectEqual(@as(usize, 10), e.particles.items.len);
    e.update(0.05);
    try std.testing.expectEqual(@as(usize, 10), e.particles.items.len);
    e.update(0.06);
    try std.testing.expectEqual(@as(usize, 0), e.particles.items.len);
}
