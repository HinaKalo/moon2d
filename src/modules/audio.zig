//! moon.audio — sound effects (with polyphonic voices), streamed music with fades, volume buses,
//! and a small procedural synthesizer for sound effects without any asset files.
const std = @import("std");
const rl = @import("raylib");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const lua_name = "audio";
pub const lua_types = .{ Sound, Music };

var device = false;
var bus_master: f32 = 1;
var bus_music: f32 = 1;
var bus_sfx: f32 = 1;

pub fn afterWindow() void {
    if (!engine.conf.audio or engine.headless) return;
    rl.initAudioDevice();
    device = rl.isAudioDeviceReady();
    engine.audio_open = device;
    if (!device) log.warn("audio device unavailable; sounds are silent", .{});
}

fn extOf(path: []const u8) [:0]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return ".wav";
    const ext = path[dot..];
    inline for (.{ ".wav", ".ogg", ".mp3", ".flac", ".qoa", ".xm", ".mod" }) |known| {
        if (std.ascii.eqlIgnoreCase(ext, known)) return known;
    }
    return ".wav";
}

// ================================================================ sounds
const max_voices = 16;

const SoundData = struct {
    base: rl.Sound = undefined,
    voices: [max_voices]rl.Sound = undefined,
    nvoices: usize = 0,
    next: usize = 0,
    loaded: bool = false,
    volume: f32 = 1,
    duration: f32 = 0,
    path: ?[]const u8 = null,
    refs: u32 = 1,

    fn load(self: *SoundData, wave: rl.Wave, voices: usize) void {
        self.duration = if (wave.sampleRate > 0) @as(f32, @floatFromInt(wave.frameCount)) / @as(f32, @floatFromInt(wave.sampleRate)) else 0;
        if (!device) return;
        self.base = rl.loadSoundFromWave(wave);
        self.voices[0] = self.base;
        self.nvoices = @max(1, @min(voices, max_voices));
        for (1..self.nvoices) |i| self.voices[i] = rl.loadSoundAlias(self.base);
        self.loaded = true;
    }

    fn unload(self: *SoundData) void {
        if (self.loaded and device) {
            for (1..self.nvoices) |i| rl.unloadSoundAlias(self.voices[i]);
            rl.unloadSound(self.base);
        }
        self.loaded = false;
    }
};

var sound_cache: std.StringHashMapUnmanaged(*SoundData) = .empty;

pub const Sound = struct {
    pub const lua_meta = "moon.Sound";
    data: *SoundData,

    pub const lua_methods = .{
        .play = play,
        .stop = stop,
        .is_playing = isPlaying,
        .set_volume = setVolume,
        .duration = duration,
    };
    pub const lua_docs = .{
        .play = .{ "opts?: {volume?: number, pitch?: number, pan?: number}", "", "Play on the next free voice (pan 0 = left, 0.5 = center, 1 = right)." },
        .stop = .{ "", "", "Stop all voices." },
        .is_playing = .{ "", "boolean", "Any voice is playing." },
        .set_volume = .{ "v: number", "", "Base volume of this sound (0..1)." },
        .duration = .{ "", "number", "Length in seconds." },
    };

    const PlayOpts = struct { volume: f32 = 1, pitch: f32 = 1, pan: f32 = 0.5 };

    fn play(self: *Sound, opts: ?PlayOpts) void {
        const d = self.data;
        if (!d.loaded) return;
        const o = opts orelse PlayOpts{};
        // prefer an idle voice; otherwise steal round-robin
        var idx = d.next;
        for (0..d.nvoices) |k| {
            const i = (d.next + k) % d.nvoices;
            if (!rl.isSoundPlaying(d.voices[i])) {
                idx = i;
                break;
            }
        }
        d.next = (idx + 1) % d.nvoices;
        const v = d.voices[idx];
        rl.setSoundVolume(v, std.math.clamp(o.volume * d.volume * bus_sfx, 0, 4));
        rl.setSoundPitch(v, @max(0.01, o.pitch));
        rl.setSoundPan(v, std.math.clamp(o.pan, 0, 1));
        rl.playSound(v);
    }
    fn stop(self: *Sound) void {
        const d = self.data;
        if (!d.loaded) return;
        for (0..d.nvoices) |i| rl.stopSound(d.voices[i]);
    }
    fn isPlaying(self: *Sound) bool {
        const d = self.data;
        if (!d.loaded) return false;
        for (0..d.nvoices) |i| if (rl.isSoundPlaying(d.voices[i])) return true;
        return false;
    }
    fn setVolume(self: *Sound, v: f32) void {
        self.data.volume = @max(0, v);
    }
    fn duration(self: *Sound) f32 {
        return self.data.duration;
    }
    pub fn luaGc(self: *Sound) void {
        const d = self.data;
        if (d.refs > 1) {
            d.refs -= 1;
            return;
        }
        if (d.path) |p| {
            _ = sound_cache.remove(p);
            engine.gpa.free(p);
        }
        d.unload();
        engine.gpa.destroy(d);
    }
};

fn loadSoundFile(d: *SoundData, path: []const u8, voices: usize) !void {
    const bytes = try engine.vfs.read(path);
    defer engine.gpa.free(bytes);
    const wave = try rl.loadWaveFromMemory(extOf(path), bytes);
    defer rl.unloadWave(wave);
    d.load(wave, voices);
}

// ================================================================ music
const MusicData = struct {
    music: rl.Music = undefined,
    bytes: []u8 = &.{},
    loaded: bool = false,
    playing: bool = false,
    volume: f32 = 1,
    fade_from: f32 = 1,
    fade_to: f32 = 1,
    fade_time: f32 = 0,
    fade_len: f32 = 0,
    stop_after_fade: bool = false,
    path: []const u8 = "",
};

var musics: std.ArrayList(*MusicData) = .empty;

fn applyMusicVolume(m: *MusicData) void {
    if (m.loaded) rl.setMusicVolume(m.music, std.math.clamp(m.volume * bus_music, 0, 4));
}

pub const Music = struct {
    pub const lua_meta = "moon.Music";
    data: *MusicData,

    pub const lua_methods = .{
        .play = play,
        .stop = stop,
        .pause = pause,
        .@"resume" = resumeMusic,
        .is_playing = isPlaying,
        .set_volume = setVolume,
        .volume = getVolume,
        .set_pitch = setPitch,
        .set_loop = setLoop,
        .seek = seek,
        .position = position,
        .length = length,
        .fade = fade,
    };
    pub const lua_docs = .{
        .play = .{ "fade_in?: number", "", "Start from the beginning, optionally fading in over seconds." },
        .stop = .{ "fade_out?: number", "", "Stop, optionally fading out over seconds first." },
        .pause = .{ "", "", "Pause." },
        .@"resume" = .{ "", "", "Resume after pause." },
        .is_playing = .{ "", "boolean", "Playing (not paused/stopped)." },
        .set_volume = .{ "v: number", "", "Volume 0..1 (cancels a running fade)." },
        .volume = .{ "", "number", "Current volume." },
        .set_pitch = .{ "p: number", "", "Playback speed/pitch." },
        .set_loop = .{ "loop: boolean", "", "Loop at the end (default true)." },
        .seek = .{ "seconds: number", "", "Jump to a position." },
        .position = .{ "", "number", "Current position in seconds." },
        .length = .{ "", "number", "Length in seconds." },
        .fade = .{ "to: number, seconds: number", "", "Fade the volume to `to` over time." },
    };

    fn play(self: *Music, fade_in: ?f32) void {
        const m = self.data;
        if (!m.loaded) return;
        rl.stopMusicStream(m.music);
        rl.playMusicStream(m.music);
        m.playing = true;
        m.stop_after_fade = false;
        if (fade_in) |f| if (f > 0) {
            const target = if (m.fade_len > 0) m.fade_to else m.volume;
            m.volume = 0;
            startFade(m, target, f);
        };
        applyMusicVolume(m);
    }
    fn stop(self: *Music, fade_out: ?f32) void {
        const m = self.data;
        if (!m.loaded) return;
        if (fade_out) |f| if (f > 0 and m.playing) {
            startFade(m, 0, f);
            m.stop_after_fade = true;
            return;
        };
        rl.stopMusicStream(m.music);
        m.playing = false;
    }
    fn pause(self: *Music) void {
        if (!self.data.loaded) return;
        rl.pauseMusicStream(self.data.music);
        self.data.playing = false;
    }
    fn resumeMusic(self: *Music) void {
        if (!self.data.loaded) return;
        rl.resumeMusicStream(self.data.music);
        self.data.playing = true;
    }
    fn isPlaying(self: *Music) bool {
        return self.data.playing;
    }
    fn setVolume(self: *Music, v: f32) void {
        self.data.volume = @max(0, v);
        self.data.fade_len = 0;
        applyMusicVolume(self.data);
    }
    fn getVolume(self: *Music) f32 {
        return self.data.volume;
    }
    fn setPitch(self: *Music, p: f32) void {
        if (self.data.loaded) rl.setMusicPitch(self.data.music, @max(0.01, p));
    }
    fn setLoop(self: *Music, loop: bool) void {
        self.data.music.looping = loop;
    }
    fn seek(self: *Music, s: f32) void {
        if (self.data.loaded) rl.seekMusicStream(self.data.music, @max(0, s));
    }
    fn position(self: *Music) f32 {
        if (!self.data.loaded) return 0;
        return rl.getMusicTimePlayed(self.data.music);
    }
    fn length(self: *Music) f32 {
        if (!self.data.loaded) return 0;
        return rl.getMusicTimeLength(self.data.music);
    }
    fn fade(self: *Music, to: f32, secs: f32) void {
        startFade(self.data, to, secs);
        self.data.stop_after_fade = false;
    }
    pub fn luaGc(self: *Music) void {
        const m = self.data;
        if (m.loaded) {
            rl.stopMusicStream(m.music);
            rl.unloadMusicStream(m.music);
        }
        for (musics.items, 0..) |x, i| if (x == m) {
            _ = musics.swapRemove(i);
            break;
        };
        engine.gpa.free(m.bytes);
        engine.gpa.destroy(m);
    }
};

fn startFade(m: *MusicData, to: f32, secs: f32) void {
    if (secs <= 0) {
        m.volume = to;
        m.fade_len = 0;
        applyMusicVolume(m);
        return;
    }
    m.fade_from = m.volume;
    m.fade_to = to;
    m.fade_time = 0;
    m.fade_len = secs;
}

pub fn afterFrame(dt: f64) void {
    for (musics.items) |m| {
        if (!m.loaded) continue;
        if (m.fade_len > 0) {
            m.fade_time += @floatCast(dt);
            const t = std.math.clamp(m.fade_time / m.fade_len, 0, 1);
            m.volume = m.fade_from + (m.fade_to - m.fade_from) * t;
            applyMusicVolume(m);
            if (t >= 1) {
                m.fade_len = 0;
                if (m.stop_after_fade) {
                    rl.stopMusicStream(m.music);
                    m.playing = false;
                    m.stop_after_fade = false;
                }
            }
        }
        if (m.playing) {
            rl.updateMusicStream(m.music);
            if (!m.music.looping and !rl.isMusicStreamPlaying(m.music)) m.playing = false;
        }
    }
}

// ================================================================ synth
pub const Wave = enum { square, sine, saw, triangle, noise };

pub const SynthParams = struct {
    wave: Wave = .square,
    freq: f32 = 440,
    /// frequency change per second (Hz/s), e.g. -800 for a falling "pew"
    slide: f32 = 0,
    /// multiplier applied to slide each second (acceleration)
    slide_accel: f32 = 0,
    attack: f32 = 0.005,
    sustain: f32 = 0.08,
    decay: f32 = 0.12,
    volume: f32 = 0.5,
    duty: f32 = 0.5,
    vibrato: f32 = 0,
    vibrato_speed: f32 = 8,
    /// arpeggio: frequency multiplier applied after `arp_time` seconds
    arp: f32 = 1,
    arp_time: f32 = 0,
    min_freq: f32 = 20,
    lowpass: f32 = 1,
    seed: u64 = 1,
    voices: i32 = 4,
};

const sample_rate = 44100;

/// Render a sound effect into 16-bit mono samples. Caller frees.
pub fn render(alloc: std.mem.Allocator, p: SynthParams) ![]i16 {
    const total = @max(0.01, p.attack + p.sustain + p.decay);
    const n: usize = @intFromFloat(total * sample_rate);
    const out = try alloc.alloc(i16, n);
    var rng = std.Random.DefaultPrng.init(p.seed);
    const r = rng.random();
    var phase: f32 = 0;
    var freq = p.freq;
    var slide = p.slide;
    var noise_val: f32 = r.float(f32) * 2 - 1;
    var last_phase_int: i64 = 0;
    var filtered: f32 = 0;
    const dt: f32 = 1.0 / @as(f32, sample_rate);
    for (out, 0..) |*s, i| {
        const t = @as(f32, @floatFromInt(i)) * dt;
        slide += slide * p.slide_accel * dt;
        freq = @max(p.min_freq, freq + slide * dt);
        var f = freq;
        if (p.arp_time > 0 and t >= p.arp_time) f *= p.arp;
        if (p.vibrato > 0) f *= 1 + p.vibrato * @sin(t * p.vibrato_speed * std.math.tau);
        phase += f * dt;
        const ph = phase - @floor(phase);
        const v: f32 = switch (p.wave) {
            .square => if (ph < p.duty) 1 else -1,
            .sine => @sin(ph * std.math.tau),
            .saw => ph * 2 - 1,
            .triangle => 1 - 4 * @abs(ph - 0.5),
            .noise => blk: {
                const pi: i64 = @intFromFloat(@floor(phase * 2));
                if (pi != last_phase_int) {
                    last_phase_int = pi;
                    noise_val = r.float(f32) * 2 - 1;
                }
                break :blk noise_val;
            },
        };
        // envelope
        var env: f32 = 1;
        if (t < p.attack) {
            env = t / @max(p.attack, 1e-5);
        } else if (t > p.attack + p.sustain) {
            env = 1 - (t - p.attack - p.sustain) / @max(p.decay, 1e-5);
        }
        env = std.math.clamp(env, 0, 1);
        filtered += (v - filtered) * std.math.clamp(p.lowpass, 0.01, 1);
        const sample = filtered * env * std.math.clamp(p.volume, 0, 1);
        s.* = @intFromFloat(std.math.clamp(sample, -1, 1) * 32000);
    }
    return out;
}

fn synth(params: ?SynthParams) !Sound {
    const p = params orelse SynthParams{};
    const d = try engine.gpa.create(SoundData);
    d.* = .{};
    const samples = try render(engine.gpa, p);
    defer engine.gpa.free(samples);
    d.duration = @as(f32, @floatFromInt(samples.len)) / sample_rate;
    if (device) {
        const wave: rl.Wave = .{
            .frameCount = @intCast(samples.len),
            .sampleRate = sample_rate,
            .sampleSize = 16,
            .channels = 1,
            .data = @ptrCast(samples.ptr),
        };
        d.load(wave, @intCast(@max(1, p.voices)));
    }
    return .{ .data = d };
}

// ================================================================ Lua API
pub const lua_api = .{
    .sound = sound,
    .music = music,
    .synth = synth,
    .volume = busVolume,
    .set_volume = setBusVolume,
    .stop_all = stopAll,
    .available = available,
};

pub const lua_docs = .{
    .sound = .{ "path: string, opts?: {voices?: integer}", "moon.Sound", "Load a sound effect (wav/ogg/mp3/flac/qoa), cached by path. `voices` = how many copies can overlap (default 4)." },
    .music = .{ "path: string", "moon.Music", "Open a streamed music track (ogg/mp3/wav/flac/qoa/xm/mod). Loops by default." },
    .synth = .{ "params?: {wave?: 'square'|'sine'|'saw'|'triangle'|'noise', freq?: number, slide?: number, slide_accel?: number, attack?: number, sustain?: number, decay?: number, volume?: number, duty?: number, vibrato?: number, vibrato_speed?: number, arp?: number, arp_time?: number, lowpass?: number, seed?: integer, voices?: integer}", "moon.Sound", "Generate a sound effect procedurally (jumps, coins, lasers, hits) without asset files." },
    .volume = .{ "bus: 'master'|'music'|'sfx'", "number", "Volume of a bus." },
    .set_volume = .{ "bus: 'master'|'music'|'sfx', v: number", "", "Set a bus volume (0..1)." },
    .stop_all = .{ "", "", "Stop all music streams." },
    .available = .{ "", "boolean", "An audio device is open." },
};

const SoundOpts = struct { voices: i32 = 4 };

fn sound(p: []const u8, opts: ?SoundOpts) !Sound {
    if (sound_cache.get(p)) |d| {
        d.refs += 1;
        return .{ .data = d };
    }
    const d = try engine.gpa.create(SoundData);
    d.* = .{};
    loadSoundFile(d, p, @intCast(@max(1, (opts orelse SoundOpts{}).voices))) catch |e| {
        engine.gpa.destroy(d);
        return bind.fail("cannot load '{s}' ({s})", .{ p, @errorName(e) });
    };
    d.path = try engine.gpa.dupe(u8, p);
    try sound_cache.put(engine.gpa, d.path.?, d);
    return .{ .data = d };
}

fn music(p: []const u8) !Music {
    const m = try engine.gpa.create(MusicData);
    m.* = .{ .path = engine.dupe(p) };
    errdefer engine.gpa.destroy(m);
    m.bytes = engine.vfs.read(p) catch |e| return bind.fail("cannot load '{s}' ({s})", .{ p, @errorName(e) });
    if (device) {
        m.music = rl.loadMusicStreamFromMemory(extOf(p), m.bytes) catch {
            engine.gpa.free(m.bytes);
            return bind.fail("cannot decode music '{s}'", .{p});
        };
        m.music.looping = true;
        m.loaded = true;
    }
    try musics.append(engine.gpa, m);
    return .{ .data = m };
}

const Bus = enum { master, music, sfx };

fn busVolume(bus: Bus) f32 {
    return switch (bus) {
        .master => bus_master,
        .music => bus_music,
        .sfx => bus_sfx,
    };
}

fn setBusVolume(bus: Bus, v: f32) void {
    const x = std.math.clamp(v, 0, 1);
    switch (bus) {
        .master => {
            bus_master = x;
            if (device) rl.setMasterVolume(x);
        },
        .music => {
            bus_music = x;
            for (musics.items) |m| applyMusicVolume(m);
        },
        .sfx => bus_sfx = x,
    }
}

fn stopAll() void {
    for (musics.items) |m| if (m.loaded) {
        rl.stopMusicStream(m.music);
        m.playing = false;
    };
}

fn available() bool {
    return device;
}

pub fn onFileChanged(path: []const u8) void {
    const d = sound_cache.get(path) orelse return;
    const voices = d.nvoices;
    d.unload();
    loadSoundFile(d, path, @max(1, voices)) catch return;
    log.info("reloaded sound {s}", .{path});
}

pub fn shutdown() void {
    // Lua objects are collected before this; anything left is released here.
    sound_cache.clearAndFree(engine.gpa);
    musics.clearAndFree(engine.gpa);
    if (device) rl.closeAudioDevice();
    device = false;
    engine.audio_open = false;
}

test "synth renders an envelope" {
    const s = try render(std.testing.allocator, .{ .attack = 0.01, .sustain = 0.01, .decay = 0.01 });
    defer std.testing.allocator.free(s);
    try std.testing.expectEqual(@as(usize, 1323), s.len);
    // starts and ends near silence
    try std.testing.expect(@abs(@as(i32, s[0])) < 100);
    try std.testing.expect(@abs(@as(i32, s[s.len - 1])) < 2000);
}
