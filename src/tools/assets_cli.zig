//! `moon2d assets search <words...> [--category c] [--refresh]` and
//! `moon2d assets add <id...> [--game dir]`: the moon asset library (https://assets.moonl.cloud)
//! from the command line. The catalog (/api/catalog) is cached for a day in the user's cache
//! folder; `add` downloads /download/<id>.zip, checks the file's sha256 against the catalog, and
//! puts it where moon.assets finds it by key:
//!   images  assets/<category>/<id>.png            key "<category>.<id>"
//!   strips  + assets/<category>/<id>.anim.lua     an animation with the catalog's frame timing/pivot
//!   music   assets/music/<id>.ogg                 key "music.<id>" (streamed)
//!   sounds  assets/sfx/<id>.wav|ogg               key "sfx.<id>"
//! and appends a line to assets/CREDITS.txt.
const std = @import("std");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");

const base_url = "https://assets.moonl.cloud";

fn out(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    std.Io.File.stdout().writeStreamingAll(engine.io, s) catch {};
}

fn cacheDir(a: std.mem.Allocator) ![]u8 {
    if (engine.getEnv("LOCALAPPDATA")) |d| return std.fmt.allocPrint(a, "{s}/moon2d", .{d});
    if (engine.getEnv("XDG_CACHE_HOME")) |d| return std.fmt.allocPrint(a, "{s}/moon2d", .{d});
    if (engine.getEnv("HOME")) |d| return std.fmt.allocPrint(a, "{s}/.cache/moon2d", .{d});
    return a.dupe(u8, ".moon2d-cache");
}

fn download(a: std.mem.Allocator, url: []const u8) ![]u8 {
    var client: std.http.Client = .{ .allocator = a, .io = engine.io };
    defer client.deinit();
    var body: std.Io.Writer.Allocating = .init(a);
    errdefer body.deinit();
    const res = try client.fetch(.{
        .location = .{ .url = url },
        .headers = .{ .user_agent = .{ .override = "moon2d-assets" } },
        .response_writer = &body.writer,
    });
    if (res.status != .ok) {
        log.err("{s}: HTTP {d}", .{ url, @intFromEnum(res.status) });
        return error.HttpError;
    }
    return body.toOwnedSlice();
}

/// The catalog JSON (cached; refreshed when older than a day or when asked).
fn catalog(a: std.mem.Allocator, refresh: bool) ![]u8 {
    const io = engine.io;
    const dir_path = try cacheDir(a);
    defer a.free(dir_path);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, dir_path);
    var dir = try cwd.openDir(io, dir_path, .{});
    defer dir.close(io);
    if (!refresh) {
        if (dir.statFile(io, "catalog.json", .{})) |st| {
            const now = std.Io.Timestamp.now(io, .real).nanoseconds;
            const age_s = @divTrunc(now - st.mtime.nanoseconds, std.time.ns_per_s);
            if (age_s < 24 * 3600) {
                if (dir.readFileAlloc(io, "catalog.json", a, .unlimited)) |data| return data else |_| {}
            }
        } else |_| {}
    }
    log.info("downloading the asset catalog...", .{});
    const data = try download(a, base_url ++ "/api/catalog");
    dir.writeFile(io, .{ .sub_path = "catalog.json", .data = data }) catch {};
    return data;
}

fn str(v: std.json.Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return if (f == .string) f.string else null;
}

fn num(v: std.json.Value, key: []const u8) ?f64 {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return switch (f) {
        .integer => |i| @floatFromInt(i),
        .float => |x| x,
        else => null,
    };
}

fn containsFold(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (hay.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// moon2d assets search <words...> [--category c] [--refresh] [--limit n]
pub fn search(args: []const []const u8) u8 {
    const a = engine.gpa;
    var words: std.ArrayList([]const u8) = .empty;
    defer words.deinit(a);
    var category: ?[]const u8 = null;
    var refresh = false;
    var limit: usize = 40;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--category") and i + 1 < args.len) {
            i += 1;
            category = args[i];
        } else if (std.mem.eql(u8, args[i], "--refresh")) {
            refresh = true;
        } else if (std.mem.eql(u8, args[i], "--limit") and i + 1 < args.len) {
            i += 1;
            limit = std.fmt.parseInt(usize, args[i], 10) catch 40;
        } else words.append(a, args[i]) catch return 1;
    }
    const data = catalog(a, refresh) catch |e| {
        log.err("cannot get the catalog: {s}", .{@errorName(e)});
        return 1;
    };
    defer a.free(data);
    var parsed = std.json.parseFromSlice(std.json.Value, a, data, .{}) catch {
        log.err("the catalog is not valid JSON", .{});
        return 1;
    };
    defer parsed.deinit();
    const assets = (parsed.value.object.get("assets") orelse return 1).array.items;
    var shown: usize = 0;
    var total: usize = 0;
    const fields = [_][]const u8{ "id", "label", "category", "theme", "usage", "action", "actor", "pose", "view", "collection" };
    for (assets) |e| {
        if (category) |cat| if (!std.mem.eql(u8, str(e, "category") orelse "", cat)) continue;
        var all = true;
        for (words.items) |w| {
            var hit = false;
            for (fields) |f| if (str(e, f)) |s| if (containsFold(s, w)) {
                hit = true;
                break;
            };
            if (!hit) {
                all = false;
                break;
            }
        }
        if (!all) continue;
        total += 1;
        if (shown >= limit) continue;
        shown += 1;
        const frames = num(e, "frames") orelse 1;
        out("{s: <36} {s: <11} {s}  {d}x{d}{s}", .{
            str(e, "id") orelse "?",                      str(e, "category") orelse "?", str(e, "label") orelse "",
            @as(i64, @intFromFloat(num(e, "width") orelse 0)), @as(i64, @intFromFloat(num(e, "height") orelse 0)),
            if (frames > 1) " (animated)" else "",
        });
    }
    out("{d} match(es){s}  add one: moon2d assets add <id> [--game dir]", .{ total, if (total > shown) " (showing the first ones; narrow it down or use --limit)" else "" });
    return 0;
}

fn zipEntry(a: std.mem.Allocator, zip_path: []const u8, dir: std.Io.Dir, want: []const u8) !?[]u8 {
    const io = engine.io;
    var file = try dir.openFile(io, zip_path, .{});
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(io, &buf);
    var it = try std.zip.Iterator.init(&reader);
    var name_buf: [1024]u8 = undefined;
    while (try it.next()) |entry| {
        const name = try entry.getFilename(&reader, &name_buf, .{});
        if (!std.mem.eql(u8, name, want)) continue;
        var w: std.Io.Writer.Allocating = .init(a);
        errdefer w.deinit();
        try entry.extractTo(&reader, &w.writer);
        return try w.toOwnedSlice();
    }
    return null;
}

fn addOne(a: std.mem.Allocator, id: []const u8, game: std.Io.Dir, cache: std.Io.Dir) !void {
    const io = engine.io;
    for (id) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_') return error.BadId;
    const url = try std.fmt.allocPrint(a, base_url ++ "/download/{s}.zip", .{id});
    defer a.free(url);
    const zip = try download(a, url);
    defer a.free(zip);
    const zip_name = try std.fmt.allocPrint(a, "{s}.zip", .{id});
    defer a.free(zip_name);
    try cache.writeFile(io, .{ .sub_path = zip_name, .data = zip });
    defer cache.deleteFile(io, zip_name) catch {};

    const cat_text = (try zipEntry(a, zip_name, cache, "catalog.json")) orelse return error.NoCatalog;
    defer a.free(cat_text);
    var parsed = try std.json.parseFromSlice(std.json.Value, a, cat_text, .{});
    defer parsed.deinit();
    const list = (parsed.value.object.get("assets") orelse return error.NoCatalog).array.items;
    const entry = for (list) |e| {
        if (std.mem.eql(u8, str(e, "id") orelse "", id)) break e;
    } else return error.NotInCatalog;
    const file = str(entry, "file") orelse return error.NotInCatalog;
    const blob = (try zipEntry(a, zip_name, cache, file)) orelse return error.FileMissing;
    defer a.free(blob);
    if (str(entry, "sha256")) |want| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(blob, &digest, .{});
        const got = std.fmt.bytesToHex(digest, .lower);
        if (!std.mem.eql(u8, &got, want)) return error.ChecksumMismatch;
    }

    const category = str(entry, "category") orelse "misc";
    const ext = std.fs.path.extension(file);
    const usage = str(entry, "usage") orelse "";
    const folder: []const u8 = if (std.mem.eql(u8, category, "audio"))
        (if (std.mem.eql(u8, usage, "bgm") or std.mem.eql(u8, usage, "music")) "music" else "sfx")
    else
        category;
    const rel = try std.fmt.allocPrint(a, "assets/{s}/{s}{s}", .{ folder, id, ext });
    defer a.free(rel);
    try game.createDirPath(io, std.fs.path.dirname(rel).?);
    try game.writeFile(io, .{ .sub_path = rel, .data = blob });
    const key = try std.fmt.allocPrint(a, "{s}.{s}", .{ folder, id });
    defer a.free(key);

    // animated strips: a sheet spec moon.assets turns into an animation under the same key
    const frames = num(entry, "frames") orelse 1;
    if (frames > 1) {
        var fw = num(entry, "width") orelse 0;
        var fh = num(entry, "height") orelse 0;
        if (entry.object.get("frameSize")) |fsz| if (fsz == .array and fsz.array.items.len == 2) {
            fw = switch (fsz.array.items[0]) {
                .integer => |v| @floatFromInt(v),
                else => fw,
            };
            fh = switch (fsz.array.items[1]) {
                .integer => |v| @floatFromInt(v),
                else => fh,
            };
        };
        var spec: std.ArrayList(u8) = .empty;
        defer spec.deinit(a);
        const loop = if (entry.object.get("loop")) |l| (l == .bool and l.bool) else true;
        try spec.print(a, "-- moon asset library: {s} ({s})\nreturn {{\n  image = \"{s}\",\n  frame = {{ {d}, {d} }},\n", .{ id, str(entry, "label") orelse "", key, fw, fh });
        if (entry.object.get("pivot")) |pv| if (pv == .array and pv.array.items.len == 2) {
            try spec.print(a, "  ox = {d}, oy = {d},\n", .{ pv.array.items[0].integer, pv.array.items[1].integer });
        };
        try spec.print(a, "  anims = {{\n    {s} = {{ from = 1, to = {d}, loop = {s}", .{ str(entry, "action") orelse str(entry, "pose") orelse "default", @as(i64, @intFromFloat(frames)), if (loop) "true" else "false" });
        var timed = false;
        if (entry.object.get("frameDurationsMs")) |ds| if (ds == .array) {
            try spec.appendSlice(a, ", durations = { ");
            for (ds.array.items, 0..) |d, k| {
                const ms: f64 = switch (d) {
                    .integer => |v| @floatFromInt(v),
                    .float => |v| v,
                    else => 100,
                };
                try spec.print(a, "{s}{d}", .{ if (k > 0) ", " else "", ms / 1000.0 });
            }
            try spec.appendSlice(a, " }");
            timed = true;
        };
        if (!timed) if (num(entry, "frameDurationMs")) |ms| {
            try spec.print(a, ", duration = {d}", .{ms / 1000.0});
        };
        try spec.appendSlice(a, " },\n  },\n}\n");
        const anim_rel = try std.fmt.allocPrint(a, "assets/{s}/{s}.anim.lua", .{ folder, id });
        defer a.free(anim_rel);
        try game.writeFile(io, .{ .sub_path = anim_rel, .data = spec.items });
    }

    // credits
    var credits: std.ArrayList(u8) = .empty;
    defer credits.deinit(a);
    if (game.readFileAlloc(io, "assets/CREDITS.txt", a, .unlimited)) |old| {
        defer a.free(old);
        try credits.appendSlice(a, old);
    } else |_| {
        try credits.appendSlice(a, "Assets from the moon asset library (https://assets.moonl.cloud):\n");
    }
    const line = try std.fmt.allocPrint(a, "{s} - {s} ({s})\n", .{ id, str(entry, "label") orelse "", str(entry, "source") orelse file });
    defer a.free(line);
    if (std.mem.indexOf(u8, credits.items, line) == null) try credits.appendSlice(a, line);
    try game.writeFile(io, .{ .sub_path = "assets/CREDITS.txt", .data = credits.items });

    out("added {s} -> {s}   key \"{s}\"{s}", .{ id, rel, key, if (frames > 1) " (animation)" else "" });
}

/// moon2d assets add <id...> [--game dir]
pub fn add(args: []const []const u8) u8 {
    const a = engine.gpa;
    const io = engine.io;
    var game_path: []const u8 = ".";
    var ids: std.ArrayList([]const u8) = .empty;
    defer ids.deinit(a);
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--game") and i + 1 < args.len) {
            i += 1;
            game_path = args[i];
        } else ids.append(a, args[i]) catch return 1;
    }
    if (ids.items.len == 0) {
        log.err("usage: moon2d assets add <id...> [--game dir]", .{});
        return 1;
    }
    var game = std.Io.Dir.cwd().openDir(io, game_path, .{}) catch |e| {
        log.err("cannot open game folder '{s}': {s}", .{ game_path, @errorName(e) });
        return 1;
    };
    defer game.close(io);
    const cache_path = cacheDir(a) catch return 1;
    defer a.free(cache_path);
    std.Io.Dir.cwd().createDirPath(io, cache_path) catch {};
    var cache = std.Io.Dir.cwd().openDir(io, cache_path, .{}) catch return 1;
    defer cache.close(io);
    var failed: u8 = 0;
    for (ids.items) |id| {
        addOne(a, id, game, cache) catch |e| {
            log.err("{s}: {s}", .{ id, @errorName(e) });
            failed = 1;
        };
    }
    return failed;
}
