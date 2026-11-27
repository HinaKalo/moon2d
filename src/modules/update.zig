//! moon.updater — the native half of desktop self-updates (moon.online drives it): files are
//! written next to the executable through a `.part` file, checked against their SHA-256, then
//! renamed into place. The running executable is moved aside first (Windows allows renaming a
//! running exe, not overwriting it). Paths may not leave the install directory.
//!
//! `moon2d manifest <dir>` writes the manifest.json a server hosts next to the files.
const std = @import("std");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const crypto = @import("crypto.zig");

pub const lua_name = "updater";

pub const lua_api = .{
    .install_dir = installDir,
    .local_sha256 = localSha256,
    .write = write,
    .restart = restart,
    .cleanup = cleanup,
};

pub const lua_docs = .{
    .install_dir = .{ "", "string?", "Directory of the running executable (nil on the web)." },
    .local_sha256 = .{ "path: string", "string?", "SHA-256 (hex) of a file in the install directory, nil if missing." },
    .write = .{ "path: string, data: string, sha256: string", "boolean, string?", "Install a file: written to path.part, verified, renamed into place (the running exe is moved to .old first)." },
    .restart = .{ "", "boolean", "Start the executable again with the same arguments and quit this one (after an update)." },
    .cleanup = .{ "", "integer", "Delete .old and .part leftovers of earlier updates; returns how many." },
};

/// "a/b.txt" only: no absolute paths, no "..", no drive letters, no backslashes, no NUL.
pub fn safeRelative(path: []const u8) bool {
    if (path.len == 0 or path.len > 400) return false;
    if (path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null or std.mem.indexOfScalar(u8, path, ':') != null or std.mem.indexOfScalar(u8, path, 0) != null) return false;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, "..") or std.mem.eql(u8, seg, ".")) return false;
    }
    return true;
}

fn exeDir() ![]u8 {
    if (comptime engine.is_web) return error.Unsupported;
    if (engine.run_opts.install_dir) |d| {
        std.Io.Dir.cwd().createDirPath(engine.io, d) catch {};
        return engine.gpa.dupe(u8, d);
    }
    return std.process.executableDirPathAlloc(engine.io, engine.gpa);
}

fn installDir(l: *c.State) bind.Pushed {
    const d = exeDir() catch {
        c.lua_pushnil(l);
        return .{ .n = 1 };
    };
    defer engine.gpa.free(d);
    bind.pushStr(l, d);
    return .{ .n = 1 };
}

fn localSha256(l: *c.State, path: []const u8) !bind.Pushed {
    if (!safeRelative(path)) return bind.fail("update: unsafe path '{s}'", .{path});
    const d = exeDir() catch {
        c.lua_pushnil(l);
        return .{ .n = 1 };
    };
    defer engine.gpa.free(d);
    const full = try std.fs.path.join(engine.gpa, &.{ d, path });
    defer engine.gpa.free(full);
    const digest = crypto.fileDigest(full) orelse {
        c.lua_pushnil(l);
        return .{ .n = 1 };
    };
    var hex: [64]u8 = undefined;
    bind.pushStr(l, std.fmt.bufPrint(&hex, "{x}", .{&digest}) catch unreachable);
    return .{ .n = 1 };
}

fn write(l: *c.State, path: []const u8, data: []const u8, sha256: []const u8) !bind.Pushed {
    const io = engine.io;
    const a = engine.gpa;
    if (!safeRelative(path)) return bind.fail("update: unsafe path '{s}'", .{path});
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &d, .{});
    var hex: [64]u8 = undefined;
    _ = std.fmt.bufPrint(&hex, "{x}", .{&d}) catch unreachable;
    if (!std.ascii.eqlIgnoreCase(&hex, sha256)) {
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, "checksum mismatch");
        return .{ .n = 2 };
    }
    const dir_path = exeDir() catch return bind.fail("update: no install directory here", .{});
    defer a.free(dir_path);
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{}) catch |e| return bind.fail("update: {s}", .{@errorName(e)});
    defer dir.close(io);
    if (std.fs.path.dirname(path)) |parent| dir.createDirPath(io, parent) catch {};
    const part = try std.fmt.allocPrint(a, "{s}.part", .{path});
    defer a.free(part);
    dir.writeFile(io, .{ .sub_path = part, .data = data }) catch |e| {
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, @errorName(e));
        return .{ .n = 2 };
    };
    // the written file must hash the same (disk full, antivirus truncation...)
    const part_full = try std.fs.path.join(a, &.{ dir_path, part });
    defer a.free(part_full);
    const check: [32]u8 = crypto.fileDigest(part_full) orelse @splat(0);
    if (!std.mem.eql(u8, &check, &d)) {
        dir.deleteFile(io, part) catch {};
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, "written file does not verify");
        return .{ .n = 2 };
    }
    // the running executable cannot be replaced in place on Windows: move it aside
    const old = try std.fmt.allocPrint(a, "{s}.old", .{path});
    defer a.free(old);
    dir.deleteFile(io, old) catch {};
    dir.rename(path, dir, old, io) catch {};
    dir.rename(part, dir, path, io) catch |e| {
        dir.rename(old, dir, path, io) catch {};
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, @errorName(e));
        return .{ .n = 2 };
    };
    dir.deleteFile(io, old) catch {}; // fails for the running exe: cleanup() gets it next start
    log.info("update: installed {s}", .{path});
    c.lua_pushboolean(l, 1);
    return .{ .n = 1 };
}

fn restart() bool {
    if (comptime engine.is_web) return false;
    const io = engine.io;
    const a = engine.gpa;
    const exe = std.process.executablePathAlloc(io, a) catch return false;
    defer a.free(exe);
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(a);
    argv.append(a, exe) catch return false;
    if (engine.run_opts.game_path.len > 0 and !std.mem.eql(u8, engine.run_opts.game_path, ".")) argv.append(a, engine.run_opts.game_path) catch return false;
    if (engine.run_opts.args.len > 0) {
        argv.append(a, "--") catch return false;
        for (engine.run_opts.args) |arg| argv.append(a, arg) catch return false;
    }
    _ = std.process.spawn(io, .{ .argv = argv.items }) catch return false;
    engine.quit_requested = true;
    return true;
}

fn cleanup() i64 {
    if (comptime engine.is_web) return 0;
    const io = engine.io;
    const a = engine.gpa;
    const dir_path = exeDir() catch return 0;
    defer a.free(dir_path);
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return 0;
    defer dir.close(io);
    var walker = dir.walk(a) catch return 0;
    defer walker.deinit();
    var removed: std.ArrayList([]u8) = .empty;
    defer {
        for (removed.items) |p| a.free(p);
        removed.deinit(a);
    }
    while (walker.next(io) catch null) |e| {
        if (e.kind != .file) continue;
        if (std.mem.endsWith(u8, e.path, ".old") or std.mem.endsWith(u8, e.path, ".part")) {
            removed.append(a, a.dupe(u8, e.path) catch continue) catch {};
        }
    }
    var n: i64 = 0;
    for (removed.items) |p| {
        dir.deleteFile(io, p) catch continue;
        n += 1;
    }
    return n;
}

/// moon2d manifest <dir> [--version v]: manifest.json listing every file with its size and SHA-256.
pub fn writeManifest(dir_path: []const u8, version: []const u8) u8 {
    const io = engine.io;
    const a = engine.gpa;
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch |e| {
        log.err("manifest: cannot open {s}: {s}", .{ dir_path, @errorName(e) });
        return 1;
    };
    defer dir.close(io);
    var walker = dir.walk(a) catch return 1;
    defer walker.deinit();
    const Entry = struct { path: []u8, size: u64, sha: [64]u8 };
    var list: std.ArrayList(Entry) = .empty;
    defer {
        for (list.items) |e| a.free(e.path);
        list.deinit(a);
    }
    while (walker.next(io) catch null) |e| {
        if (e.kind != .file) continue;
        const rel = a.dupe(u8, e.path) catch return 1;
        std.mem.replaceScalar(u8, rel, '\\', '/');
        if (!safeRelative(rel) or std.mem.indexOfScalar(u8, rel, '"') != null) {
            log.warn("manifest: skipping {s} (unusable file name)", .{rel});
            a.free(rel);
            continue;
        }
        if (std.mem.eql(u8, rel, "manifest.json") or std.mem.endsWith(u8, rel, ".old") or std.mem.endsWith(u8, rel, ".part") or std.mem.endsWith(u8, rel, ".pdb")) {
            a.free(rel);
            continue;
        }
        const full = std.fs.path.join(a, &.{ dir_path, rel }) catch return 1;
        defer a.free(full);
        const digest = crypto.fileDigest(full) orelse {
            log.err("manifest: cannot read {s}", .{full});
            a.free(rel);
            return 1;
        };
        const st = dir.statFile(io, e.path, .{}) catch {
            a.free(rel);
            return 1;
        };
        var ent: Entry = .{ .path = rel, .size = st.size, .sha = undefined };
        _ = std.fmt.bufPrint(&ent.sha, "{x}", .{&digest}) catch unreachable;
        list.append(a, ent) catch return 1;
    }
    std.mem.sort(Entry, list.items, {}, struct {
        fn lt(_: void, x: Entry, y: Entry) bool {
            return std.mem.order(u8, x.path, y.path) == .lt;
        }
    }.lt);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const w = &out.writer;
    w.print("{{\n  \"version\": \"{s}\",\n  \"files\": [\n", .{version}) catch return 1;
    for (list.items, 0..) |e, i| {
        w.print("    {{ \"path\": \"{s}\", \"size\": {d}, \"sha256\": \"{s}\" }}{s}\n", .{ e.path, e.size, e.sha, if (i + 1 < list.items.len) "," else "" }) catch return 1;
    }
    w.writeAll("  ]\n}\n") catch return 1;
    dir.writeFile(io, .{ .sub_path = "manifest.json", .data = out.written() }) catch |e| {
        log.err("manifest: cannot write: {s}", .{@errorName(e)});
        return 1;
    };
    log.info("manifest: {d} files, version {s} -> {s}/manifest.json", .{ list.items.len, version, dir_path });
    return 0;
}

test "update paths stay inside the install directory" {
    try std.testing.expect(safeRelative("game.exe"));
    try std.testing.expect(safeRelative("data/levels/a.lua"));
    try std.testing.expect(!safeRelative("../evil.exe"));
    try std.testing.expect(!safeRelative("a/../../b"));
    try std.testing.expect(!safeRelative("/etc/passwd"));
    try std.testing.expect(!safeRelative("C:/Windows/x.dll"));
    try std.testing.expect(!safeRelative("a\\b"));
    try std.testing.expect(!safeRelative("a//b"));
    try std.testing.expect(!safeRelative(""));
}
