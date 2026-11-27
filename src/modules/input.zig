//! moon.input — action mapping over keyboard, mouse and gamepads, evaluated per fixed tick.
//!
//! Device state is sampled at the start of each tick. Presses that start and end between two ticks
//! (possible on high refresh rate displays) are latched, so no tap is ever lost. Actions keep the tick
//! of their last press, which gives input buffering for free: `pressed("jump", 6)` is true for 6 ticks
//! after the press until `consume("jump")`.
//!
//! Recording stores per-tick action states and mouse data; replay feeds them back instead of devices.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const gfx = @import("gfx.zig");

pub const lua_name = "input";

const max_keys = 512;
const max_pads = 4;
const max_pad_buttons = 18;
const max_axes = 6;
const max_mouse = 7;

// ---------------------------------------------------------------- device snapshots
const Snapshot = struct {
    keys: [max_keys]bool = @splat(false),
    mouse: [max_mouse]bool = @splat(false),
    pad: [max_pads][max_pad_buttons]bool = @splat(@splat(false)),
    axes: [max_pads][max_axes]f32 = @splat(@splat(0)),
    mx: f32 = 0,
    my: f32 = 0,
};

var cur: Snapshot = .{};
var prev: Snapshot = .{};
var latch_keys: [max_keys]bool = @splat(false);
var latch_repeat: [max_keys]bool = @splat(false);
var cur_repeat: [max_keys]bool = @splat(false);
var latch_mouse: [max_mouse]bool = @splat(false);
var latch_pad: [max_pads][max_pad_buttons]bool = @splat(@splat(false));
var wheel_acc: [2]f32 = .{ 0, 0 };
/// tick at which each raw source was consumed (see consume)
var key_consumed: [max_keys]i64 = @splat(-1);
var mouse_consumed: [max_mouse]i64 = @splat(-1);
var pad_consumed: [max_pads][max_pad_buttons]i64 = @splat(@splat(-1));
var wheel_tick: [2]f32 = .{ 0, 0 };
var text_buf: std.ArrayList(u8) = .empty;
pub var deadzone: f32 = 0.25;
var last_device: enum { keyboard, mouse, gamepad } = .keyboard;
var listen_result: ?Source = null;
var listening = false;

// ---------------------------------------------------------------- sources & actions
const SourceKind = enum(u8) { key, key2, mouse, pad, axis_pos, axis_neg };
pub const Source = struct {
    kind: SourceKind,
    code: u16,
    code2: u16 = 0,
    pad: i8 = -1, // -1 = any pad

    fn value(self: Source, s: *const Snapshot) f32 {
        return switch (self.kind) {
            .key => if (s.keys[self.code]) 1 else 0,
            .key2 => if (s.keys[self.code] or s.keys[self.code2]) 1 else 0,
            .mouse => if (s.mouse[self.code]) 1 else 0,
            .pad => blk: {
                if (self.pad >= 0) break :blk if (s.pad[@intCast(self.pad)][self.code]) 1 else 0;
                for (0..max_pads) |p| if (s.pad[p][self.code]) break :blk 1;
                break :blk 0;
            },
            .axis_pos, .axis_neg => blk: {
                var best: f32 = 0;
                const lo: usize = if (self.pad >= 0) @intCast(self.pad) else 0;
                const hi: usize = if (self.pad >= 0) lo + 1 else max_pads;
                for (lo..hi) |p| {
                    var v = s.axes[p][self.code];
                    if (self.kind == .axis_neg) v = -v;
                    // triggers report -1..1 at rest -1 on some drivers; map them to 0..1
                    if (self.code >= 4) v = (s.axes[p][self.code] + 1) / 2;
                    if (v > best) best = v;
                }
                break :blk if (best < deadzone) 0 else @min(1, (best - deadzone) / (1 - deadzone));
            },
        };
    }
};

const Action = struct {
    name: []const u8,
    sources: std.ArrayList(Source) = .empty,
    down: bool = false,
    was_down: bool = false,
    value: f32 = 0,
    press_tick: i64 = -1_000_000,
    release_tick: i64 = -1_000_000,
    consumed_tick: i64 = -1_000_000,
    held_ticks: u32 = 0,
};

var actions: std.StringArrayHashMapUnmanaged(Action) = .empty;
var tick_index: i64 = 0;

// ---------------------------------------------------------------- recording / replay
const RecFrame = struct { bits: u64, values_start: u32, mx: f32, my: f32, mouse: u8, raw_start: u32 = 0, raw_len: u16 = 0 };
/// raw button codes in recordings: keys are 1..511, gamepad buttons 1000 + pad * 32 + button
const pad_code_base = 1000;
var recording = false;
var replaying = false;
var rec_frames: std.ArrayList(RecFrame) = .empty;
var rec_values: std.ArrayList(f32) = .empty;
var rec_raw: std.ArrayList(u16) = .empty;
var rec_names: std.ArrayList([]const u8) = .empty;
var rec_hashes: std.AutoHashMapUnmanaged(u64, u64) = .empty;
/// what is being replayed (kept apart from what is being recorded, so both can run at once)
var replay_hashes: std.AutoHashMapUnmanaged(u64, u64) = .empty;
var replay_frames: std.ArrayList(RecFrame) = .empty;
var replay_values: std.ArrayList(f32) = .empty;
var replay_raw: std.ArrayList(u16) = .empty;
var replay_names: std.ArrayList([]const u8) = .empty;
var replay_pos: usize = 0;
pub var replay_mismatch: ?u64 = null;
var rec_path: ?[]const u8 = null;
/// Results of async work (HTTP responses, ...) by kind and request number, so a replay does not
/// depend on the network: recorded when delivered, fed back instead of doing the work.
const Event = struct { kind: []const u8, seq: u64, data: []u8 };
var rec_events: std.ArrayList(Event) = .empty;
var replay_events: std.ArrayList(Event) = .empty;
pub var rec_seed: i64 = 0;
/// game arguments stored in the recording (a replay without -- args uses them)
pub var replay_args: []const []const u8 = &.{};

// ---------------------------------------------------------------- name parsing
fn keyFromName(name: []const u8) ?u16 {
    const aliases = std.StaticStringMap(rl.KeyboardKey).initComptime(.{
        .{ "esc", .escape },         .{ "return", .enter },       .{ "0", .zero },              .{ "1", .one },
        .{ "2", .two },              .{ "3", .three },            .{ "4", .four },              .{ "5", .five },
        .{ "6", .six },              .{ "7", .seven },            .{ "8", .eight },             .{ "9", .nine },
        .{ "`", .grave },            .{ "pageup", .page_up },     .{ "pagedown", .page_down },  .{ "lshift", .left_shift },
        .{ "rshift", .right_shift }, .{ "lctrl", .left_control }, .{ "rctrl", .right_control }, .{ "lalt", .left_alt },
        .{ "ralt", .right_alt },     .{ "del", .delete },
    });
    if (aliases.get(name)) |k| return @intCast(@backingInt(k));
    const k = std.meta.stringToEnum(rl.KeyboardKey, name) orelse return null;
    const v = @backingInt(k);
    if (v <= 0 or v >= max_keys) return null;
    return @intCast(v);
}

fn padButtonFromName(name: []const u8) ?u16 {
    const aliases = std.StaticStringMap(rl.GamepadButton).initComptime(.{
        .{ "a", .right_face_down },     .{ "b", .right_face_right },    .{ "x", .right_face_left },
        .{ "y", .right_face_up },       .{ "lb", .left_trigger_1 },     .{ "rb", .right_trigger_1 },
        .{ "lt", .left_trigger_2 },     .{ "rt", .right_trigger_2 },    .{ "back", .middle_left },
        .{ "select", .middle_left },    .{ "start", .middle_right },    .{ "guide", .middle },
        .{ "ls", .left_thumb },         .{ "rs", .right_thumb },        .{ "dpup", .left_face_up },
        .{ "dpdown", .left_face_down }, .{ "dpleft", .left_face_left }, .{ "dpright", .left_face_right },
    });
    if (aliases.get(name)) |b| return @intCast(@backingInt(b));
    const b = std.meta.stringToEnum(rl.GamepadButton, name) orelse return null;
    return @intCast(@backingInt(b));
}

fn axisFromName(name: []const u8) ?u16 {
    const map = std.StaticStringMap(u16).initComptime(.{
        .{ "leftx", 0 },   .{ "lefty", 1 },   .{ "rightx", 2 }, .{ "righty", 3 },
        .{ "lt", 4 },      .{ "rt", 5 },      .{ "left_x", 0 }, .{ "left_y", 1 },
        .{ "right_x", 2 }, .{ "right_y", 3 },
    });
    return map.get(name);
}

/// "key:space", "mouse:left", "pad:a", "pad2:start", "axis:leftx+", "axis1:righty-", "shift"/"ctrl"/"alt".
pub fn parseSource(spec: []const u8) ?Source {
    const colon = std.mem.indexOfScalar(u8, spec, ':') orelse {
        if (std.mem.eql(u8, spec, "shift")) return .{ .kind = .key2, .code = @backingInt(rl.KeyboardKey.left_shift), .code2 = @backingInt(rl.KeyboardKey.right_shift) };
        if (std.mem.eql(u8, spec, "ctrl")) return .{ .kind = .key2, .code = @backingInt(rl.KeyboardKey.left_control), .code2 = @backingInt(rl.KeyboardKey.right_control) };
        if (std.mem.eql(u8, spec, "alt")) return .{ .kind = .key2, .code = @backingInt(rl.KeyboardKey.left_alt), .code2 = @backingInt(rl.KeyboardKey.right_alt) };
        // bare key name
        return if (keyFromName(spec)) |k| .{ .kind = .key, .code = k } else null;
    };
    const dev = spec[0..colon];
    const name = spec[colon + 1 ..];
    if (std.mem.eql(u8, dev, "key")) {
        if (parseSource(name)) |s| if (s.kind == .key2) return s;
        return if (keyFromName(name)) |k| .{ .kind = .key, .code = k } else null;
    }
    if (std.mem.eql(u8, dev, "mouse")) {
        const b = std.meta.stringToEnum(rl.MouseButton, name) orelse return null;
        return .{ .kind = .mouse, .code = @intCast(@backingInt(b)) };
    }
    if (std.mem.startsWith(u8, dev, "pad")) {
        const pad: i8 = if (dev.len > 3) (std.fmt.parseInt(i8, dev[3..], 10) catch return null) - 1 else -1;
        if (pad >= max_pads) return null;
        const b = padButtonFromName(name) orelse return null;
        return .{ .kind = .pad, .code = b, .pad = pad };
    }
    if (std.mem.startsWith(u8, dev, "axis")) {
        const pad: i8 = if (dev.len > 4) (std.fmt.parseInt(i8, dev[4..], 10) catch return null) - 1 else -1;
        if (name.len < 2) return null;
        const last = name[name.len - 1];
        const neg = last == '-';
        const base = if (last == '+' or last == '-') name[0 .. name.len - 1] else name;
        const a = axisFromName(base) orelse return null;
        return .{ .kind = if (neg) .axis_neg else .axis_pos, .code = a, .pad = pad };
    }
    return null;
}

fn sourceName(s: Source, buf: []u8) []const u8 {
    return switch (s.kind) {
        .key => std.fmt.bufPrint(buf, "key:{s}", .{std.enums.tagName(rl.KeyboardKey, @fromBackingInt(@intCast(s.code))) orelse "?"}) catch "?",
        .key2 => if (s.code == @backingInt(rl.KeyboardKey.left_shift)) "shift" else if (s.code == @backingInt(rl.KeyboardKey.left_control)) "ctrl" else "alt",
        .mouse => std.fmt.bufPrint(buf, "mouse:{s}", .{std.enums.tagName(rl.MouseButton, @fromBackingInt(@intCast(s.code))) orelse "?"}) catch "?",
        .pad => blk: {
            const short = [_][]const u8{ "unknown", "dpup", "dpright", "dpdown", "dpleft", "y", "b", "a", "x", "lb", "lt", "rb", "rt", "back", "guide", "start", "ls", "rs" };
            const n = if (s.code < short.len) short[s.code] else "?";
            if (s.pad >= 0) break :blk std.fmt.bufPrint(buf, "pad{d}:{s}", .{ s.pad + 1, n }) catch "?";
            break :blk std.fmt.bufPrint(buf, "pad:{s}", .{n}) catch "?";
        },
        .axis_pos, .axis_neg => blk: {
            const names = [_][]const u8{ "leftx", "lefty", "rightx", "righty", "lt", "rt" };
            const sg: []const u8 = if (s.kind == .axis_pos) "+" else "-";
            if (s.pad >= 0) break :blk std.fmt.bufPrint(buf, "axis{d}:{s}{s}", .{ s.pad + 1, names[s.code], sg }) catch "?";
            break :blk std.fmt.bufPrint(buf, "axis:{s}{s}", .{ names[s.code], sg }) catch "?";
        },
    };
}

// ---------------------------------------------------------------- per-frame / per-tick (app.zig)
pub fn frameBegin() void {
    if (!engine.canDraw()) return;
    var k: usize = 1;
    while (k < max_keys) : (k += 1) {
        const key: rl.KeyboardKey = @fromBackingInt(@intCast(@as(c_int, @intCast(k))));
        if (rl.isKeyPressed(key)) {
            latch_keys[k] = true;
            last_device = .keyboard;
            if (listening and listen_result == null) listen_result = .{ .kind = .key, .code = @intCast(k) };
        }
        if (rl.isKeyPressedRepeat(key) or rl.isKeyPressed(key)) latch_repeat[k] = true;
    }
    for (0..max_mouse) |b| {
        if (rl.isMouseButtonPressed(@fromBackingInt(@intCast(@as(c_int, @intCast(b)))))) {
            latch_mouse[b] = true;
            last_device = .mouse;
        }
    }
    for (0..max_pads) |p| {
        if (!rl.isGamepadAvailable(@intCast(p))) continue;
        for (1..max_pad_buttons) |b| {
            if (rl.isGamepadButtonPressed(@intCast(p), @fromBackingInt(@intCast(@as(c_int, @intCast(b)))))) {
                latch_pad[p][b] = true;
                last_device = .gamepad;
                if (listening and listen_result == null) listen_result = .{ .kind = .pad, .code = @intCast(b) };
            }
        }
    }
    const wv = rl.getMouseWheelMoveV();
    wheel_acc[0] += wv.x;
    wheel_acc[1] += wv.y;
    var ch = rl.getCharPressed();
    while (ch > 0) : (ch = rl.getCharPressed()) {
        var buf: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(@intCast(ch), &buf) catch continue;
        text_buf.appendSlice(engine.gpa, buf[0..n]) catch {};
    }
}

fn sampleDevices() void {
    prev = cur;
    if (!engine.canDraw()) return;
    var k: usize = 1;
    while (k < max_keys) : (k += 1) {
        cur.keys[k] = rl.isKeyDown(@fromBackingInt(@intCast(@as(c_int, @intCast(k))))) or latch_keys[k];
        cur_repeat[k] = latch_repeat[k];
        latch_keys[k] = false;
        latch_repeat[k] = false;
    }
    for (0..max_mouse) |b| {
        cur.mouse[b] = rl.isMouseButtonDown(@fromBackingInt(@intCast(@as(c_int, @intCast(b))))) or latch_mouse[b];
        latch_mouse[b] = false;
    }
    for (0..max_pads) |p| {
        const avail = rl.isGamepadAvailable(@intCast(p));
        for (1..max_pad_buttons) |b| {
            cur.pad[p][b] = avail and (rl.isGamepadButtonDown(@intCast(p), @fromBackingInt(@intCast(@as(c_int, @intCast(b))))) or latch_pad[p][b]);
            latch_pad[p][b] = false;
        }
        for (0..max_axes) |a| {
            cur.axes[p][a] = if (avail and a < @as(usize, @intCast(rl.getGamepadAxisCount(@intCast(p))))) rl.getGamepadAxisMovement(@intCast(p), @fromBackingInt(@intCast(@as(c_int, @intCast(a))))) else (if (a >= 4) -1 else 0);
            if (avail and @abs(cur.axes[p][a]) > 0.5 and a < 4) last_device = .gamepad;
        }
    }
    const mp = rl.getMousePosition();
    cur.mx = (mp.x - gfx.view_x) / gfx.view_sx;
    cur.my = (mp.y - gfx.view_y) / gfx.view_sy;
    wheel_tick = wheel_acc;
    wheel_acc = .{ 0, 0 };
}

pub fn tickBegin() void {
    tick_index += 1;
    if (replaying) {
        applyReplayFrame();
        if (recording) recordFrame();
    } else {
        sampleDevices();
        var it = actions.iterator();
        while (it.next()) |e| {
            const a = e.value_ptr;
            var v: f32 = 0;
            for (a.sources.items) |s| v = @max(v, s.value(&cur));
            setActionState(a, v);
        }
        if (recording) recordFrame();
    }
}

fn setActionState(a: *Action, v: f32) void {
    a.was_down = a.down;
    a.value = v;
    a.down = v > 0.5 or (v > 0 and a.down and v > 0.3); // small hysteresis for analog sources
    if (a.down and !a.was_down) a.press_tick = tick_index;
    if (!a.down and a.was_down) a.release_tick = tick_index;
    a.held_ticks = if (a.down) a.held_ticks + 1 else 0;
}

// ---------------------------------------------------------------- recording
fn recordFrame() void {
    var bits: u64 = 0;
    const start: u32 = @intCast(rec_values.items.len);
    var i: usize = 0;
    var it = actions.iterator();
    while (it.next()) |e| : (i += 1) {
        if (i >= 64) break;
        if (e.value_ptr.down) bits |= @as(u64, 1) << @intCast(i);
        rec_values.append(engine.gpa, e.value_ptr.value) catch {};
    }
    var mb: u8 = 0;
    for (0..3) |b| if (cur.mouse[b]) {
        mb |= @as(u8, 1) << @intCast(b);
    };
    const raw_start: u32 = @intCast(rec_raw.items.len);
    for (1..max_keys) |k| if (cur.keys[k]) rec_raw.append(engine.gpa, @intCast(k)) catch {};
    for (0..max_pads) |p| for (1..max_pad_buttons) |b| if (cur.pad[p][b]) {
        rec_raw.append(engine.gpa, @intCast(pad_code_base + p * 32 + b)) catch {};
    };
    const raw_len: u16 = @intCast(rec_raw.items.len - raw_start);
    rec_frames.append(engine.gpa, .{ .bits = bits, .values_start = start, .mx = cur.mx, .my = cur.my, .mouse = mb, .raw_start = raw_start, .raw_len = raw_len }) catch {};
}

fn applyReplayFrame() void {
    prev = cur;
    if (replay_pos >= replay_frames.items.len) {
        // recording exhausted: everything released
        var it = actions.iterator();
        while (it.next()) |e| setActionState(e.value_ptr, 0);
        return;
    }
    const f = replay_frames.items[replay_pos];
    replay_pos += 1;
    cur.mx = f.mx;
    cur.my = f.my;
    for (0..3) |b| cur.mouse[b] = (f.mouse >> @intCast(b)) & 1 == 1;
    // raw keys / pad buttons (UI navigation, debug keys, key_pressed queries)
    cur.keys = @splat(false);
    cur.pad = @splat(@splat(false));
    for (replay_raw.items[f.raw_start .. f.raw_start + f.raw_len]) |code| {
        if (code < max_keys) {
            cur.keys[code] = true;
        } else if (code >= pad_code_base) {
            const pc = code - pad_code_base;
            if (pc / 32 < max_pads and pc % 32 < max_pad_buttons) cur.pad[pc / 32][pc % 32] = true;
        }
    }
    for (0..max_keys) |k| cur_repeat[k] = cur.keys[k] and !prev.keys[k];
    for (replay_names.items, 0..) |name, i| {
        const a = actions.getPtr(name) orelse continue;
        const v = if (f.values_start + i < replay_values.items.len) replay_values.items[f.values_start + i] else 0;
        setActionState(a, if ((f.bits >> @intCast(@min(i, 63))) & 1 == 1) @max(v, 1) else v);
    }
}

pub fn startRecording(path: []const u8, seed: i64) void {
    recording = true;
    rec_path = engine.dupe(path);
    rec_seed = seed;
    rec_frames.clearRetainingCapacity();
    rec_values.clearRetainingCapacity();
    rec_raw.clearRetainingCapacity();
    rec_hashes.clearRetainingCapacity();
}

/// Called once actions are bound (after moon.load) to freeze the action order for the recording.
pub fn snapshotActionNames() void {
    rec_names.clearRetainingCapacity();
    var it = actions.iterator();
    while (it.next()) |e| rec_names.append(engine.gpa, e.key_ptr.*) catch {};
}

/// Store the result of async request `seq` (`kind` must be a static string, e.g. "http").
pub fn recordEvent(kind: []const u8, seq: u64, data: []const u8) void {
    if (!recording) return;
    const copy = engine.gpa.dupe(u8, data) catch return;
    rec_events.append(engine.gpa, .{ .kind = kind, .seq = seq, .data = copy }) catch engine.gpa.free(copy);
}

/// The recorded result of async request `seq`, when replaying.
pub fn replayEvent(kind: []const u8, seq: u64) ?[]const u8 {
    if (!replaying) return null;
    for (replay_events.items) |e| {
        if (e.seq == seq and std.mem.eql(u8, e.kind, kind)) return e.data;
    }
    return null;
}

pub fn recordHash(at_tick: u64, hash: u64) void {
    if (recording) rec_hashes.put(engine.gpa, at_tick, hash) catch {};
    if (replaying) {
        if (replay_hashes.get(at_tick)) |expected| {
            if (expected != hash and replay_mismatch == null) {
                replay_mismatch = at_tick;
                log.err("replay diverged at tick {d}: expected hash {x}, got {x}", .{ at_tick, expected, hash });
            }
        }
    }
}

/// Text format (diff-friendly):
///   MOONREC1 <seed> <ticks>
///   actions <name> <name> ...
///   args <arg> <arg> ...               (the game arguments of the recorded run, optional)
///   <bits hex> <mx> <my> <mouse> <v1> <v2> ... [k<code>,<code>...]   (one line per tick)
///   raw button codes: keys 1..511 (raylib key codes, e.g. 256 = escape, 32 = space),
///   gamepad buttons 1000 + pad * 32 + button
///   hash <tick> <hex>
///   event <kind> <seq> <hex bytes>     (async results, e.g. HTTP responses as moon.pack data)
pub fn saveRecording() void {
    if (!recording) return;
    const path = rec_path orelse return;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(engine.gpa);
    const w = engine.gpa;
    out.print(w, "MOONREC1 {d} {d}\nactions", .{ rec_seed, rec_frames.items.len }) catch return;
    for (rec_names.items) |n| out.print(w, " {s}", .{n}) catch return;
    out.append(w, '\n') catch return;
    if (engine.run_opts.args.len > 0) {
        out.appendSlice(w, "args") catch return;
        for (engine.run_opts.args) |arg| out.print(w, " {s}", .{arg}) catch return;
        out.append(w, '\n') catch return;
    }
    for (rec_frames.items, 0..) |f, fi| {
        out.print(w, "{x} {d:.3} {d:.3} {d}", .{ f.bits, f.mx, f.my, f.mouse }) catch return;
        const end = if (fi + 1 < rec_frames.items.len) rec_frames.items[fi + 1].values_start else @as(u32, @intCast(rec_values.items.len));
        for (rec_values.items[f.values_start..end]) |v| out.print(w, " {d:.4}", .{v}) catch return;
        if (f.raw_len > 0) {
            out.appendSlice(w, " k") catch return;
            for (rec_raw.items[f.raw_start .. f.raw_start + f.raw_len], 0..) |code, ci| {
                out.print(w, "{s}{d}", .{ if (ci > 0) "," else "", code }) catch return;
            }
        }
        out.append(w, '\n') catch return;
    }
    var ticks: std.ArrayList(u64) = .empty;
    defer ticks.deinit(w);
    var hit = rec_hashes.keyIterator();
    while (hit.next()) |k| ticks.append(w, k.*) catch return;
    std.mem.sort(u64, ticks.items, {}, std.sort.asc(u64));
    for (ticks.items) |tk| out.print(w, "hash {d} {x}\n", .{ tk, rec_hashes.get(tk).? }) catch return;
    for (rec_events.items) |e| out.print(w, "event {s} {d} {x}\n", .{ e.kind, e.seq, e.data }) catch return;
    std.Io.Dir.cwd().writeFile(engine.io, .{ .sub_path = path, .data = out.items }) catch |e| {
        log.err("cannot write recording {s}: {s}", .{ path, @errorName(e) });
        return;
    };
    log.info("recording saved: {s} ({d} ticks)", .{ path, rec_frames.items.len });
}

pub fn loadReplay(path: []const u8) !void {
    const data = try std.Io.Dir.cwd().readFileAlloc(engine.io, path, engine.gpa, .unlimited);
    defer engine.gpa.free(data);
    // tolerate CRLF files (edited or generated on Windows)
    var lines = std.mem.tokenizeAny(u8, data, "\r\n");
    const header = lines.next() orelse return error.BadRecording;
    var hit = std.mem.tokenizeScalar(u8, header, ' ');
    if (!std.mem.eql(u8, hit.next() orelse "", "MOONREC1")) return error.BadRecording;
    rec_seed = try std.fmt.parseInt(i64, hit.next() orelse return error.BadRecording, 10);
    const names_line = lines.next() orelse return error.BadRecording;
    var nit = std.mem.tokenizeScalar(u8, names_line, ' ');
    _ = nit.next();
    replay_names.clearRetainingCapacity();
    while (nit.next()) |n| try replay_names.append(engine.gpa, engine.dupe(n));
    replay_frames.clearRetainingCapacity();
    replay_values.clearRetainingCapacity();
    replay_raw.clearRetainingCapacity();
    while (lines.next()) |ln| {
        if (ln.len == 0) continue;
        var t = std.mem.tokenizeScalar(u8, ln, ' ');
        const first = t.next() orelse continue;
        if (std.mem.eql(u8, first, "args")) {
            var list: std.ArrayList([]const u8) = .empty;
            while (t.next()) |arg| try list.append(engine.arena, engine.dupe(arg));
            replay_args = list.items;
            continue;
        }
        if (std.mem.eql(u8, first, "event")) {
            const kind = t.next() orelse continue;
            const seq = try std.fmt.parseInt(u64, t.next() orelse continue, 10);
            const hex = t.next() orelse "";
            if (hex.len % 2 != 0) return error.BadRecording;
            const bytes = try engine.gpa.alloc(u8, hex.len / 2);
            _ = std.fmt.hexToBytes(bytes, hex) catch {
                engine.gpa.free(bytes);
                return error.BadRecording;
            };
            try replay_events.append(engine.gpa, .{ .kind = engine.dupe(kind), .seq = seq, .data = bytes });
            continue;
        }
        if (std.mem.eql(u8, first, "hash")) {
            const at = try std.fmt.parseInt(u64, t.next() orelse continue, 10);
            const h = try std.fmt.parseInt(u64, t.next() orelse continue, 16);
            try replay_hashes.put(engine.gpa, at, h);
            continue;
        }
        const bits = try std.fmt.parseInt(u64, first, 16);
        const mx = try std.fmt.parseFloat(f32, t.next() orelse "0");
        const my = try std.fmt.parseFloat(f32, t.next() orelse "0");
        const mb = try std.fmt.parseInt(u8, t.next() orelse "0", 10);
        const start: u32 = @intCast(replay_values.items.len);
        const raw_start: u32 = @intCast(replay_raw.items.len);
        while (t.next()) |v| {
            if (v[0] == 'k') {
                var codes = std.mem.tokenizeScalar(u8, v[1..], ',');
                while (codes.next()) |code| try replay_raw.append(engine.gpa, try std.fmt.parseInt(u16, code, 10));
                continue;
            }
            try replay_values.append(engine.gpa, try std.fmt.parseFloat(f32, v));
        }
        const raw_len: u16 = @intCast(replay_raw.items.len - raw_start);
        try replay_frames.append(engine.gpa, .{ .bits = bits, .values_start = start, .mx = mx, .my = my, .mouse = mb, .raw_start = raw_start, .raw_len = raw_len });
    }
    replaying = true;
    replay_pos = 0;
    log.info("replaying {s}: {d} ticks, seed {d}, {d} state hashes", .{ path, replay_frames.items.len, rec_seed, replay_hashes.count() });
}

pub fn replayDone() bool {
    return replaying and replay_pos >= replay_frames.items.len;
}

pub fn isRecording() bool {
    return recording;
}

pub fn isReplaying() bool {
    return replaying;
}

// ---------------------------------------------------------------- Lua API
pub const lua_api = .{
    .bind = bindAction,
    .unbind = unbind,
    .bindings = bindings,
    .actions = listActions,
    .down = down,
    .pressed = pressed,
    .released = released,
    .value = value,
    .held = held,
    .consume = consume,
    .consume_raw = consumeRaw,
    .axis = axis,
    .vector = vector,
    .key_down = keyDown,
    .key_pressed = keyPressed,
    .key_released = keyReleased,
    .key_repeat = keyRepeat,
    .mouse = mouse,
    .mouse_down = mouseDown,
    .mouse_pressed = mousePressed,
    .mouse_released = mouseReleased,
    .wheel = wheel,
    .pad_down = padDown,
    .pad_pressed = padPressed,
    .pad_axis = padAxis,
    .pad_connected = padConnected,
    .pad_name = padName,
    .rumble = rumble,
    .text = text,
    .last_device = lastDevice,
    .listen = listen,
    .set_deadzone = setDeadzone,
    .set_cursor = setCursor,
    .show_cursor = showCursor,
    .touches = touches,
    .tick = tick,
    .replaying = isReplayingLua,
    .record_hash = recordHashLua,
};

pub const lua_docs = .{
    .bind = .{ "action: string, sources: string[]", "", "Bind an action to sources: 'key:space', 'space', 'shift', 'mouse:left', 'pad:a', 'pad2:start', 'axis:leftx-', 'axis:lt'. Replaces previous bindings." },
    .unbind = .{ "action: string", "", "Remove an action." },
    .bindings = .{ "action: string", "string[]", "Sources bound to an action (for saving or showing prompts)." },
    .actions = .{ "", "string[]", "All bound action names." },
    .down = .{ "action: string", "boolean", "Action is held this tick." },
    .pressed = .{ "action: string, buffer?: integer", "boolean", "Action went down this tick, or within the last `buffer` ticks and not consumed." },
    .released = .{ "action: string", "boolean", "Action went up this tick." },
    .value = .{ "action: string", "number", "Analog value 0..1 (1 for digital sources)." },
    .held = .{ "action: string", "integer", "Number of ticks the action has been held (0 when up)." },
    .consume = .{ "action: string", "", "Mark the current (buffered) press as used: `pressed` returns false until the next press, and the action's keys/buttons no longer report this press to raw queries (key_pressed, mouse_pressed, pad_pressed) this tick." },
    .consume_raw = .{ "source: string", "", "Consume one raw source ('key:escape', 'pad:b', 'mouse:left') for this tick." },
    .axis = .{ "neg: string, pos: string", "number", "value(pos) - value(neg), in -1..1." },
    .vector = .{ "left: string, right: string, up: string, down: string", "number, number", "2D direction from four actions, length clamped to 1." },
    .key_down = .{ "key: string", "boolean", "Raw key held (not recorded in replays)." },
    .key_pressed = .{ "key: string", "boolean", "Raw key went down this tick." },
    .key_released = .{ "key: string", "boolean", "Raw key went up this tick." },
    .key_repeat = .{ "key: string", "boolean", "Raw key pressed or auto-repeated (text editing)." },
    .mouse = .{ "", "number, number", "Mouse position in virtual (game) coordinates." },
    .mouse_down = .{ "button?: 'left'|'right'|'middle'", "boolean", "Mouse button held." },
    .mouse_pressed = .{ "button?: 'left'|'right'|'middle'", "boolean", "Mouse button went down this tick." },
    .mouse_released = .{ "button?: 'left'|'right'|'middle'", "boolean", "Mouse button went up this tick." },
    .wheel = .{ "", "number, number", "Wheel movement since the previous tick (x, y)." },
    .pad_down = .{ "button: string, pad?: integer", "boolean", "Raw gamepad button (pad 1..4, default any)." },
    .pad_pressed = .{ "button: string, pad?: integer", "boolean", "Raw gamepad button went down this tick (honors consume)." },
    .pad_axis = .{ "axis: 'leftx'|'lefty'|'rightx'|'righty'|'lt'|'rt', pad?: integer", "number", "Raw gamepad axis value." },
    .pad_connected = .{ "pad?: integer", "boolean", "Gamepad is connected (default pad 1)." },
    .pad_name = .{ "pad?: integer", "string?", "Gamepad name." },
    .rumble = .{ "pad: integer, left: number, right: number, seconds: number", "", "Gamepad vibration." },
    .text = .{ "", "string", "UTF-8 text typed since the previous call (consumes it)." },
    .last_device = .{ "", "'keyboard'|'mouse'|'gamepad'", "Device used most recently (for button prompts)." },
    .listen = .{ "start?: boolean", "string?", "Rebinding helper: listen(true) starts, then listen() returns the next pressed source like 'key:x' or 'pad:a'." },
    .set_deadzone = .{ "dz: number", "", "Analog stick deadzone (default 0.25)." },
    .set_cursor = .{ "name: 'default'|'arrow'|'ibeam'|'crosshair'|'pointing_hand'|'resize_ew'|'resize_ns'|'resize_all'|'not_allowed'", "", "Mouse cursor shape." },
    .show_cursor = .{ "visible: boolean", "", "Show or hide the mouse cursor." },
    .touches = .{ "", "{x: number, y: number, id: integer}[]", "Active touch points in virtual coordinates." },
    .tick = .{ "", "integer", "Index of the current input tick." },
    .replaying = .{ "", "boolean", "True while a recording is being replayed." },
    .record_hash = .{ "hash: integer", "", "Record (or verify, during replay) a state hash for this tick." },
};

fn bindAction(l: *c.State, name: []const u8, list: bind.Table) !void {
    const gop = try actions.getOrPut(engine.gpa, name);
    if (!gop.found_existing) {
        const owned = engine.dupe(name);
        gop.key_ptr.* = owned;
        gop.value_ptr.* = .{ .name = owned };
    }
    gop.value_ptr.sources.clearRetainingCapacity();
    const n = c.lua_rawlen(l, list.idx);
    var i: c.Integer = 1;
    while (i <= n) : (i += 1) {
        _ = c.lua_rawgeti(l, list.idx, i);
        const spec = bind.toStr(l, -1) orelse "";
        c.lua_pop(l, 1);
        const src = parseSource(spec) orelse return bind.fail("unknown input source '{s}'", .{spec});
        try gop.value_ptr.sources.append(engine.gpa, src);
    }
}

fn unbind(name: []const u8) void {
    if (actions.getPtr(name)) |a| a.sources.deinit(engine.gpa);
    _ = actions.orderedRemove(name);
}

fn bindings(l: *c.State, name: []const u8) bind.Pushed {
    c.lua_newtable(l);
    const a = actions.getPtr(name) orelse return .{ .n = 1 };
    var buf: [64]u8 = undefined;
    for (a.sources.items, 0..) |s, i| {
        bind.pushStr(l, sourceName(s, &buf));
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}

fn listActions(l: *c.State) bind.Pushed {
    c.lua_createtable(l, @intCast(actions.count()), 0);
    for (actions.keys(), 0..) |k, i| {
        bind.pushStr(l, k);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}

fn getAction(name: []const u8) !*Action {
    return actions.getPtr(name) orelse bind.fail("unknown action '{s}' (bind it with moon.input.bind)", .{name});
}

fn down(name: []const u8) !bool {
    return (try getAction(name)).down;
}

fn pressed(name: []const u8, buffer: ?i64) !bool {
    const a = try getAction(name);
    const window = buffer orelse 0;
    if (a.consumed_tick >= a.press_tick) return false;
    return tick_index - a.press_tick <= window;
}

fn released(name: []const u8) !bool {
    return (try getAction(name)).release_tick == tick_index;
}

fn value(name: []const u8) !f32 {
    return (try getAction(name)).value;
}

fn held(name: []const u8) !u32 {
    return (try getAction(name)).held_ticks;
}

/// Mark the current press of an action as handled. The press also disappears from raw queries
/// (key_pressed, key_repeat, mouse_pressed, pad_pressed) for the rest of this tick, so a menu opened
/// by Esc does not see that same Esc as "back" in its first frame.
fn consume(name: []const u8) !void {
    const a = try getAction(name);
    a.consumed_tick = tick_index;
    for (a.sources.items) |s| consumeSource(s);
}

fn consumeSource(s: Source) void {
    switch (s.kind) {
        .key => key_consumed[s.code] = tick_index,
        .key2 => {
            key_consumed[s.code] = tick_index;
            key_consumed[s.code2] = tick_index;
        },
        .mouse => mouse_consumed[s.code] = tick_index,
        .pad => {
            if (s.pad >= 0) {
                pad_consumed[@intCast(s.pad)][s.code] = tick_index;
            } else for (0..max_pads) |p| {
                pad_consumed[p][s.code] = tick_index;
            }
        },
        .axis_pos, .axis_neg => {},
    }
}

/// Consume a raw source by name ("key:escape", "pad:b", "mouse:left", ...) for this tick.
fn consumeRaw(spec: []const u8) !void {
    const s = parseSource(spec) orelse return bind.fail("unknown input source '{s}'", .{spec});
    consumeSource(s);
}

fn keyFree(k: u16) bool {
    return key_consumed[k] != tick_index;
}

fn axis(neg: []const u8, pos: []const u8) !f32 {
    return (try getAction(pos)).value - (try getAction(neg)).value;
}

fn vector(left: []const u8, right: []const u8, up: []const u8, dn: []const u8) !struct { f32, f32 } {
    var x = (try getAction(right)).value - (try getAction(left)).value;
    var y = (try getAction(dn)).value - (try getAction(up)).value;
    const len = @sqrt(x * x + y * y);
    if (len > 1) {
        x /= len;
        y /= len;
    }
    return .{ x, y };
}

fn keyCode(name: []const u8) !u16 {
    return keyFromName(name) orelse bind.fail("unknown key '{s}'", .{name});
}

fn keyDown(name: []const u8) !bool {
    if (parseSource(name)) |s| if (s.kind == .key2) return s.value(&cur) > 0;
    return cur.keys[try keyCode(name)];
}
fn keyPressed(name: []const u8) !bool {
    if (parseSource(name)) |s| if (s.kind == .key2) return s.value(&cur) > 0 and s.value(&prev) == 0 and keyFree(s.code) and keyFree(s.code2);
    const k = try keyCode(name);
    return cur.keys[k] and !prev.keys[k] and keyFree(k);
}
fn keyReleased(name: []const u8) !bool {
    const k = try keyCode(name);
    return !cur.keys[k] and prev.keys[k];
}
fn keyRepeat(name: []const u8) !bool {
    const k = try keyCode(name);
    return cur_repeat[k] and keyFree(k);
}

fn mouse() struct { f32, f32 } {
    return .{ cur.mx, cur.my };
}

fn mouseIndex(b: ?rl.MouseButton) usize {
    return @intCast(@backingInt(b orelse rl.MouseButton.left));
}
fn mouseDown(b: ?rl.MouseButton) bool {
    return cur.mouse[mouseIndex(b)];
}
fn mousePressed(b: ?rl.MouseButton) bool {
    const i = mouseIndex(b);
    return cur.mouse[i] and !prev.mouse[i] and mouse_consumed[i] != tick_index;
}
fn mouseReleased(b: ?rl.MouseButton) bool {
    const i = mouseIndex(b);
    return !cur.mouse[i] and prev.mouse[i];
}
fn wheel() struct { f32, f32 } {
    return .{ wheel_tick[0], wheel_tick[1] };
}

fn padIndex(p: ?i32) !usize {
    const v = p orelse 1;
    if (v < 1 or v > max_pads) return bind.fail("pad index must be 1..{d}", .{max_pads});
    return @intCast(v - 1);
}

fn padDown(name: []const u8, p: ?i32) !bool {
    const b = padButtonFromName(name) orelse return bind.fail("unknown pad button '{s}'", .{name});
    if (p == null) {
        for (0..max_pads) |i| if (cur.pad[i][b]) return true;
        return false;
    }
    return cur.pad[try padIndex(p)][b];
}
/// Raw gamepad button edge (went down this tick), honoring consume().
fn padPressed(name: []const u8, p: ?i32) !bool {
    const b = padButtonFromName(name) orelse return bind.fail("unknown pad button '{s}'", .{name});
    if (p == null) {
        for (0..max_pads) |i| if (cur.pad[i][b] and !prev.pad[i][b] and pad_consumed[i][b] != tick_index) return true;
        return false;
    }
    const i = try padIndex(p);
    return cur.pad[i][b] and !prev.pad[i][b] and pad_consumed[i][b] != tick_index;
}
fn padAxis(name: []const u8, p: ?i32) !f32 {
    const a = axisFromName(name) orelse return bind.fail("unknown axis '{s}'", .{name});
    return cur.axes[try padIndex(p)][a];
}
fn padConnected(p: ?i32) !bool {
    if (!engine.canDraw()) return false;
    return rl.isGamepadAvailable(@intCast(try padIndex(p)));
}
fn padName(p: ?i32) !?[]const u8 {
    if (!engine.canDraw()) return null;
    const i: i32 = @intCast(try padIndex(p));
    if (!rl.isGamepadAvailable(i)) return null;
    return rl.getGamepadName(i);
}
fn rumble(p: i32, left: f32, right: f32, secs: f32) !void {
    if (!engine.canDraw()) return;
    rl.setGamepadVibration(@intCast(try padIndex(p)), left, right, secs);
}

fn text(l: *c.State) bind.Pushed {
    bind.pushStr(l, text_buf.items);
    text_buf.clearRetainingCapacity();
    return .{ .n = 1 };
}

fn lastDevice() []const u8 {
    return @tagName(last_device);
}

fn listen(l: *c.State, start: ?bool) bind.Pushed {
    if (start orelse false) {
        listening = true;
        listen_result = null;
        c.lua_pushnil(l);
        return .{ .n = 1 };
    }
    if (listen_result) |s| {
        var buf: [64]u8 = undefined;
        bind.pushStr(l, sourceName(s, &buf));
        listen_result = null;
        listening = false;
        return .{ .n = 1 };
    }
    c.lua_pushnil(l);
    return .{ .n = 1 };
}

fn setDeadzone(dz: f32) void {
    deadzone = std.math.clamp(dz, 0, 0.95);
}

fn setCursor(cursor: rl.MouseCursor) void {
    if (engine.canDraw()) rl.setMouseCursor(cursor);
}
fn showCursor(visible: bool) void {
    if (!engine.canDraw()) return;
    if (visible) rl.showCursor() else rl.hideCursor();
}

fn touches(l: *c.State) bind.Pushed {
    c.lua_newtable(l);
    if (!engine.canDraw()) return .{ .n = 1 };
    const n = rl.getTouchPointCount();
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        const p = rl.getTouchPosition(i);
        c.lua_createtable(l, 0, 3);
        bind.setNum(l, -1, "x", (p.x - gfx.view_x) / gfx.view_sx);
        bind.setNum(l, -1, "y", (p.y - gfx.view_y) / gfx.view_sy);
        bind.setInt(l, -1, "id", rl.getTouchPointId(i));
        c.lua_rawseti(l, -2, i + 1);
    }
    return .{ .n = 1 };
}

fn tick() i64 {
    return tick_index;
}

fn isReplayingLua() bool {
    return replaying;
}

fn recordHashLua(h: i64) void {
    recordHash(@intCast(tick_index), @bitCast(h));
}

pub fn shutdown() void {
    saveRecording();
    var it = actions.iterator();
    while (it.next()) |e| e.value_ptr.sources.deinit(engine.gpa);
    actions.clearAndFree(engine.gpa);
    text_buf.clearAndFree(engine.gpa);
    rec_frames.clearAndFree(engine.gpa);
    rec_values.clearAndFree(engine.gpa);
    rec_raw.clearAndFree(engine.gpa);
    replay_raw.clearAndFree(engine.gpa);
    rec_names.clearAndFree(engine.gpa);
    rec_hashes.clearAndFree(engine.gpa);
    replay_hashes.clearAndFree(engine.gpa);
    replay_frames.clearAndFree(engine.gpa);
    replay_values.clearAndFree(engine.gpa);
    replay_names.clearAndFree(engine.gpa);
    for (rec_events.items) |e| engine.gpa.free(e.data);
    rec_events.clearAndFree(engine.gpa);
    for (replay_events.items) |e| engine.gpa.free(e.data);
    replay_events.clearAndFree(engine.gpa);
    recording = false;
    replaying = false;
}

/// Lua reload keeps device state and recording but forgets action bindings (main.lua re-binds them).
pub fn onLuaReload() void {
    var it = actions.iterator();
    while (it.next()) |e| e.value_ptr.sources.deinit(engine.gpa);
    actions.clearRetainingCapacity();
}

test "parse sources" {
    try std.testing.expectEqual(SourceKind.key, parseSource("key:space").?.kind);
    try std.testing.expectEqual(@as(u16, 32), parseSource("space").?.code);
    try std.testing.expectEqual(SourceKind.key2, parseSource("shift").?.kind);
    try std.testing.expectEqual(SourceKind.mouse, parseSource("mouse:right").?.kind);
    const p = parseSource("pad2:a").?;
    try std.testing.expectEqual(SourceKind.pad, p.kind);
    try std.testing.expectEqual(@as(i8, 1), p.pad);
    const ax = parseSource("axis:leftx-").?;
    try std.testing.expectEqual(SourceKind.axis_neg, ax.kind);
    try std.testing.expectEqual(@as(?Source, null), parseSource("key:nope"));
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("pad2:a", sourceName(p, &buf));
}

test "consume hides the press from raw queries this tick" {
    defer shutdown();
    const gop = try actions.getOrPut(engine.gpa, "menu");
    gop.value_ptr.* = .{ .name = "menu" };
    try gop.value_ptr.sources.append(engine.gpa, parseSource("key:escape").?);
    try gop.value_ptr.sources.append(engine.gpa, parseSource("pad:start").?);
    const esc = parseSource("key:escape").?.code;
    tick_index = 100;
    prev = .{};
    cur = .{};
    cur.keys[esc] = true;
    setActionState(gop.value_ptr, 1);
    try std.testing.expect(try keyPressed("escape"));
    try consume("menu");
    try std.testing.expect(!(try pressed("menu", null)));
    try std.testing.expect(!(try keyPressed("escape")));
    // the next press is visible again
    tick_index = 101;
    try std.testing.expect(try keyPressed("escape"));
}

test "action edges and buffering" {
    defer shutdown();
    const gop = try actions.getOrPut(engine.gpa, "jump");
    gop.value_ptr.* = .{ .name = "jump" };
    const a = gop.value_ptr;
    tick_index = 10;
    setActionState(a, 1);
    try std.testing.expect(try pressed("jump", null));
    tick_index = 11;
    setActionState(a, 1);
    try std.testing.expect(!(try pressed("jump", null)));
    try std.testing.expect(try pressed("jump", 3)); // buffered
    try consume("jump");
    try std.testing.expect(!(try pressed("jump", 3)));
    tick_index = 12;
    setActionState(a, 0);
    try std.testing.expect(try released("jump"));
}
