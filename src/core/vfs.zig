//! Virtual file system.
//!
//! Game files come from an ordered list of mounts (directory or .pak archive); later mounts override
//! earlier ones, so a mod directory mounted on top of the base game replaces individual files.
//! Saves live in a separate writable directory and are written atomically with a checksum and a
//! `.bak` fallback.
//!
//! Pak layout (little endian):
//!   "MPAK" u32 version(1) u32 count, count * { u16 name_len, name, u64 offset, u64 size }, data...
//! A fused executable is `exe ++ pak ++ u64 pak_size ++ "MPAKEND!"`.
const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const util = @import("util.zig");
const is_emscripten = @import("builtin").os.tag == .emscripten;

extern fn emscripten_run_script_string(script: [*:0]const u8) [*:0]const u8;

/// Directory listing through Emscripten's JS file system (Zig's directory iterator does not work
/// there). Returns one "d<name>" or "f<name>" line per entry, or null when the directory does not
/// exist.
fn webListDir(alloc: std.mem.Allocator, full_path: []const u8) ?[]const u8 {
    if (!is_emscripten) return null;
    for (full_path) |ch| if (ch == '\'' or ch == '\\' or ch < 0x20) return null;
    const script = std.fmt.allocPrintSentinel(alloc,
        \\(function(){{try{{var p='{s}';return FS.readdir(p).filter(function(n){{return n!=='.'&&n!=='..'}}).map(function(n){{return (FS.isDir(FS.stat(p+'/'+n).mode)?'d':'f')+n}}).join('\n')}}catch(e){{return '\x01'}}}})()
    , .{full_path}, 0) catch return null;
    defer alloc.free(script);
    const out = std.mem.span(emscripten_run_script_string(script.ptr));
    if (out.len == 1 and out[0] == 1) return null;
    return alloc.dupe(u8, out) catch null;
}

pub const pak_magic = "MPAK";
pub const fuse_magic = "MPAKEND!";

pub const Error = error{ NotFound, InvalidPath, BadPak, OutOfMemory, ReadFailed, WriteFailed };

const PakEntry = struct { offset: u64, size: u64 };

const Mount = union(enum) {
    dir: struct { root: []const u8, handle: Dir },
    pak: struct { data: []const u8, index: std.StringHashMapUnmanaged(PakEntry) },
};

pub const Vfs = struct {
    gpa: std.mem.Allocator,
    io: Io,
    mounts: std.ArrayList(Mount) = .empty,
    save_root: ?[]const u8 = null,
    save_dir: ?Dir = null,
    /// path -> mtime (ns) for every file read from a directory mount (hot reload).
    watched: std.StringHashMapUnmanaged(i96) = .empty,
    /// `watched` is updated on every read, and VM threads read files too.
    watch_lock: util.SpinLock = .{},
    /// Room VMs, background save jobs and the main VM all write saves: one at a time, so a file
    /// and its .tmp/.bak never interleave.
    save_mutex: Io.Mutex = .init,

    fn lockSaves(self: *Vfs) void {
        self.save_mutex.lockUncancelable(self.io);
    }

    fn unlockSaves(self: *Vfs) void {
        self.save_mutex.unlock(self.io);
    }

    pub fn init(gpa: std.mem.Allocator, io: Io) Vfs {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(self: *Vfs) void {
        for (self.mounts.items) |*m| switch (m.*) {
            .dir => |*d| {
                d.handle.close(self.io);
                self.gpa.free(d.root);
            },
            .pak => |*p| {
                var it = p.index.keyIterator();
                while (it.next()) |k| self.gpa.free(k.*);
                p.index.deinit(self.gpa);
                self.gpa.free(p.data);
            },
        };
        self.mounts.deinit(self.gpa);
        var wit = self.watched.keyIterator();
        while (wit.next()) |k| self.gpa.free(k.*);
        self.watched.deinit(self.gpa);
        if (self.save_dir) |d| d.close(self.io);
        if (self.save_root) |r| self.gpa.free(r);
    }

    // ------------------------------------------------------------ mounting
    pub fn mountDir(self: *Vfs, path: []const u8) !void {
        const handle = try Dir.cwd().openDir(self.io, path, .{ .iterate = true });
        try self.mounts.append(self.gpa, .{ .dir = .{ .root = try self.gpa.dupe(u8, path), .handle = handle } });
    }

    /// The game's own folder: the first directory mount (null for packed games).
    fn baseDir(self: *Vfs) ?struct { root: []const u8, handle: Dir } {
        for (self.mounts.items) |m| switch (m) {
            .dir => |d| return .{ .root = d.root, .handle = d.handle },
            .pak => {},
        };
        return null;
    }

    /// Write a file into the game folder (development tools: the editor, locale export). Written to
    /// a temporary file first, then renamed over the old one.
    pub fn writeGameFile(self: *Vfs, raw_path: []const u8, data: []const u8) !void {
        var buf: [512]u8 = undefined;
        const path = try normalize(raw_path, &buf);
        const base = self.baseDir() orelse return error.NotFound;
        if (std.fs.path.dirname(path)) |parent| try base.handle.createDirPath(self.io, parent);
        var tmp_buf: [520]u8 = undefined;
        const tmp = try std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{path});
        try base.handle.writeFile(self.io, .{ .sub_path = tmp, .data = data });
        try base.handle.rename(tmp, base.handle, path, self.io);
    }

    /// Mount a sub-folder of the game folder over everything mounted so far (mods).
    pub fn mountSub(self: *Vfs, raw_path: []const u8) !void {
        var buf: [512]u8 = undefined;
        const path = try normalize(raw_path, &buf);
        const base = self.baseDir() orelse return error.NotFound;
        const full = try std.fmt.allocPrint(self.gpa, "{s}/{s}", .{ base.root, path });
        defer self.gpa.free(full);
        try self.mountDir(full);
    }

    /// Takes ownership of `data`.
    pub fn mountPakData(self: *Vfs, data: []const u8) !void {
        var index: std.StringHashMapUnmanaged(PakEntry) = .empty;
        errdefer index.deinit(self.gpa);
        try parsePakIndex(self.gpa, data, &index);
        try self.mounts.append(self.gpa, .{ .pak = .{ .data = data, .index = index } });
    }

    pub fn mountPakFile(self: *Vfs, path: []const u8) !void {
        const data = try Dir.cwd().readFileAlloc(self.io, path, self.gpa, .unlimited);
        errdefer self.gpa.free(data);
        try self.mountPakData(data);
    }

    /// If the running executable has a pak appended, mount it. Returns true when found.
    pub fn mountFused(self: *Vfs) bool {
        const exe_path = std.process.executablePathAlloc(self.io, self.gpa) catch return false;
        defer self.gpa.free(exe_path);
        const file = Dir.cwd().openFile(self.io, exe_path, .{}) catch return false;
        defer file.close(self.io);
        const size = file.length(self.io) catch return false;
        if (size < 16) return false;
        var trailer: [16]u8 = undefined;
        const n = file.readPositionalAll(self.io, &trailer, size - 16) catch return false;
        if (n != 16 or !std.mem.eql(u8, trailer[8..16], fuse_magic)) return false;
        const pak_size = std.mem.readInt(u64, trailer[0..8], .little);
        if (pak_size + 16 > size) return false;
        const data = self.gpa.alloc(u8, @intCast(pak_size)) catch return false;
        const got = file.readPositionalAll(self.io, data, size - 16 - pak_size) catch {
            self.gpa.free(data);
            return false;
        };
        if (got != pak_size) {
            self.gpa.free(data);
            return false;
        }
        self.mountPakData(data) catch {
            self.gpa.free(data);
            return false;
        };
        return true;
    }

    // ------------------------------------------------------------ reading
    /// Read a whole file. Caller frees with `gpa`.
    pub fn read(self: *Vfs, raw_path: []const u8) ![]u8 {
        var buf: [512]u8 = undefined;
        const path = try normalize(raw_path, &buf);
        var i = self.mounts.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.mounts.items[i]) {
                .dir => |d| {
                    const data = d.handle.readFileAlloc(self.io, path, self.gpa, .unlimited) catch |e| switch (e) {
                        error.FileNotFound => continue,
                        error.IsDir => continue,
                        else => return e,
                    };
                    self.watch(d.handle, path);
                    return data;
                },
                .pak => |p| {
                    const e = p.index.get(path) orelse continue;
                    return try self.gpa.dupe(u8, p.data[@intCast(e.offset)..@intCast(e.offset + e.size)]);
                },
            }
        }
        return error.NotFound;
    }

    /// Like `read` but appends a 0 terminator (not counted in the length).
    pub fn readZ(self: *Vfs, raw_path: []const u8) ![:0]u8 {
        const data = try self.read(raw_path);
        defer self.gpa.free(data);
        const out = try self.gpa.allocSentinel(u8, data.len, 0);
        @memcpy(out, data);
        return out;
    }

    pub fn exists(self: *Vfs, raw_path: []const u8) bool {
        var buf: [512]u8 = undefined;
        const path = normalize(raw_path, &buf) catch return false;
        for (self.mounts.items) |m| switch (m) {
            .dir => |d| {
                _ = d.handle.statFile(self.io, path, .{}) catch continue;
                return true;
            },
            .pak => |p| {
                if (p.index.contains(path)) return true;
                // directory prefix
                var it = p.index.keyIterator();
                while (it.next()) |k| {
                    if (k.len > path.len and std.mem.startsWith(u8, k.*, path) and k.*[path.len] == '/') return true;
                }
            },
        };
        return false;
    }

    pub fn isDir(self: *Vfs, raw_path: []const u8) bool {
        var buf: [512]u8 = undefined;
        const path = normalize(raw_path, &buf) catch return false;
        for (self.mounts.items) |m| switch (m) {
            .dir => |d| {
                const st = d.handle.statFile(self.io, path, .{}) catch continue;
                if (st.kind == .directory) return true;
            },
            .pak => |p| {
                var it = p.index.keyIterator();
                while (it.next()) |k| {
                    if (path.len == 0) return true;
                    if (k.len > path.len and std.mem.startsWith(u8, k.*, path) and k.*[path.len] == '/') return true;
                }
            },
        };
        return false;
    }

    pub const ListEntry = struct { name: []const u8, is_dir: bool };

    /// List the merged contents of a directory. Names are allocated with `alloc`.
    pub fn list(self: *Vfs, alloc: std.mem.Allocator, raw_path: []const u8) ![]ListEntry {
        var buf: [512]u8 = undefined;
        const path = try normalize(raw_path, &buf);
        var seen: std.StringHashMapUnmanaged(bool) = .empty;
        defer seen.deinit(alloc);
        var out: std.ArrayList(ListEntry) = .empty;
        errdefer out.deinit(alloc);
        for (self.mounts.items) |m| switch (m) {
            .dir => |d| {
                if (is_emscripten) {
                    const full = if (path.len == 0) try alloc.dupe(u8, d.root) else try std.fmt.allocPrint(alloc, "{s}/{s}", .{ d.root, path });
                    defer alloc.free(full);
                    const text = webListDir(alloc, full) orelse continue;
                    defer alloc.free(text);
                    var lines = std.mem.tokenizeScalar(u8, text, '\n');
                    while (lines.next()) |ln| {
                        if (ln.len < 2 or seen.contains(ln[1..])) continue;
                        const name = try alloc.dupe(u8, ln[1..]);
                        try seen.put(alloc, name, true);
                        try out.append(alloc, .{ .name = name, .is_dir = ln[0] == 'd' });
                    }
                    continue;
                }
                var sub = (if (path.len == 0) d.handle.openDir(self.io, ".", .{ .iterate = true }) else d.handle.openDir(self.io, path, .{ .iterate = true })) catch continue;
                defer sub.close(self.io);
                var it = sub.iterate();
                while (try it.next(self.io)) |e| {
                    if (seen.contains(e.name)) continue;
                    const name = try alloc.dupe(u8, e.name);
                    try seen.put(alloc, name, true);
                    try out.append(alloc, .{ .name = name, .is_dir = e.kind == .directory });
                }
            },
            .pak => |p| {
                var it = p.index.keyIterator();
                while (it.next()) |k| {
                    var rest: []const u8 = k.*;
                    if (path.len > 0) {
                        if (!(k.len > path.len and std.mem.startsWith(u8, k.*, path) and k.*[path.len] == '/')) continue;
                        rest = k.*[path.len + 1 ..];
                    }
                    const slash = std.mem.indexOfScalar(u8, rest, '/');
                    const name_part = if (slash) |s| rest[0..s] else rest;
                    if (seen.contains(name_part)) continue;
                    const name = try alloc.dupe(u8, name_part);
                    try seen.put(alloc, name, true);
                    try out.append(alloc, .{ .name = name, .is_dir = slash != null });
                }
            },
        };
        std.mem.sort(ListEntry, out.items, {}, struct {
            fn lt(_: void, a: ListEntry, b: ListEntry) bool {
                return std.mem.lessThan(u8, a.name, b.name);
            }
        }.lt);
        return out.toOwnedSlice(alloc);
    }

    // ------------------------------------------------------------ hot reload
    fn watch(self: *Vfs, dir: Dir, path: []const u8) void {
        const st = dir.statFile(self.io, path, .{}) catch return;
        self.watch_lock.lock();
        defer self.watch_lock.unlock();
        const gop = self.watched.getOrPut(self.gpa, path) catch return;
        if (!gop.found_existing) gop.key_ptr.* = self.gpa.dupe(u8, path) catch {
            _ = self.watched.remove(path);
            return;
        };
        gop.value_ptr.* = st.mtime.nanoseconds;
    }

    fn statWatched(self: *Vfs, path: []const u8) ?i96 {
        var i = self.mounts.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.mounts.items[i]) {
                .dir => |d| {
                    const st = d.handle.statFile(self.io, path, .{}) catch continue;
                    return st.mtime.nanoseconds;
                },
                .pak => {},
            }
        }
        return null;
    }

    /// Collect watched paths whose mtime changed since last read. Updates the stored mtimes.
    pub fn changedFiles(self: *Vfs, alloc: std.mem.Allocator) ![][]const u8 {
        self.watch_lock.lock();
        defer self.watch_lock.unlock();
        var out: std.ArrayList([]const u8) = .empty;
        var it = self.watched.iterator();
        while (it.next()) |e| {
            const now = self.statWatched(e.key_ptr.*) orelse continue;
            if (now != e.value_ptr.*) {
                e.value_ptr.* = now;
                try out.append(alloc, e.key_ptr.*);
            }
        }
        return out.toOwnedSlice(alloc);
    }

    /// Real filesystem path of a file in the top-most directory mount (for APIs that need a path).
    pub fn realPath(self: *Vfs, alloc: std.mem.Allocator, raw_path: []const u8) ?[]u8 {
        var buf: [512]u8 = undefined;
        const path = normalize(raw_path, &buf) catch return null;
        var i = self.mounts.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.mounts.items[i]) {
                .dir => |d| {
                    _ = d.handle.statFile(self.io, path, .{}) catch continue;
                    return std.fmt.allocPrint(alloc, "{s}/{s}", .{ d.root, path }) catch null;
                },
                .pak => |p| if (p.index.contains(path)) return null,
            }
        }
        return null;
    }

    // ------------------------------------------------------------ saves
    pub fn setSaveRoot(self: *Vfs, root: []const u8) !void {
        try Dir.cwd().createDirPath(self.io, root);
        if (self.save_dir) |d| d.close(self.io);
        if (self.save_root) |r| self.gpa.free(r);
        self.save_root = try self.gpa.dupe(u8, root);
        self.save_dir = try Dir.cwd().openDir(self.io, root, .{ .iterate = true });
    }

    fn saveDir(self: *Vfs) !Dir {
        return self.save_dir orelse error.NotFound;
    }

    /// Raw write into the save directory (no checksum).
    pub fn saveWriteRaw(self: *Vfs, raw_name: []const u8, data: []const u8) !void {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const name = try normalize(raw_name, &buf);
        const dir = try self.saveDir();
        if (std.fs.path.dirname(name)) |parent| try dir.createDirPath(self.io, parent);
        try dir.writeFile(self.io, .{ .sub_path = name, .data = data });
    }

    pub fn saveReadRaw(self: *Vfs, raw_name: []const u8) ![]u8 {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const name = try normalize(raw_name, &buf);
        const dir = try self.saveDir();
        return dir.readFileAlloc(self.io, name, self.gpa, .unlimited) catch |e| switch (e) {
            error.FileNotFound => error.NotFound,
            else => e,
        };
    }

    /// Tests of crash safety (moon2d serve --test-kill-after-saves N / --test-kill-mid-save): the
    /// process exits with code 137, as if killed, around a save under worlds/.
    pub var test_kill_after_saves: u32 = 0;
    pub var test_kill_mid_save: bool = false;
    var world_saves: u32 = 0;

    fn testKill(what: []const u8, name: []const u8) noreturn {
        std.debug.print("test: killed {s} '{s}'\n", .{ what, name });
        std.process.exit(137);
    }

    /// Atomic checksummed write: data -> name.tmp, name -> name.bak, name.tmp -> name.
    pub fn saveWrite(self: *Vfs, raw_name: []const u8, data: []const u8) !void {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const name = try normalize(raw_name, &buf);
        const dir = try self.saveDir();
        if (std.fs.path.dirname(name)) |parent| try dir.createDirPath(self.io, parent);

        var header_buf: [64]u8 = undefined;
        const header = try std.fmt.bufPrint(&header_buf, "MOONSAVE1 {x:0>8} {d}\n", .{ std.hash.Crc32.hash(data), data.len });

        var tmp_buf: [600]u8 = undefined;
        var bak_buf: [600]u8 = undefined;
        const tmp = try std.fmt.bufPrint(&tmp_buf, "{s}.tmp", .{name});
        const bak = try std.fmt.bufPrint(&bak_buf, "{s}.bak", .{name});

        {
            var file = try dir.createFile(self.io, tmp, .{});
            defer file.close(self.io);
            try file.writeStreamingAll(self.io, header);
            try file.writeStreamingAll(self.io, data);
            // on disk before it replaces the old file (a crash leaves the old one or the new one)
            if (!is_emscripten) file.sync(self.io) catch {};
        }
        const world_save = std.mem.startsWith(u8, name, "worlds/");
        if (world_save and test_kill_mid_save) testKill("in the middle of saving", name);
        if (dir.statFile(self.io, name, .{})) |_| {
            dir.deleteFile(self.io, bak) catch {};
            try dir.rename(name, dir, bak, self.io);
        } else |_| {}
        try dir.rename(tmp, dir, name, self.io);
        if (world_save and test_kill_after_saves > 0) {
            world_saves += 1;
            if (world_saves >= test_kill_after_saves) testKill("after saving", name);
        }
    }

    pub const SaveRead = struct { data: []u8, from_backup: bool };

    /// Read a checksummed save; falls back to `.bak` when the main file is missing or corrupt.
    pub fn saveRead(self: *Vfs, raw_name: []const u8) !SaveRead {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const name = try normalize(raw_name, &buf);
        if (self.saveReadVerified(name)) |d| return .{ .data = d, .from_backup = false } else |_| {}
        var bak_buf: [600]u8 = undefined;
        const bak = try std.fmt.bufPrint(&bak_buf, "{s}.bak", .{name});
        const d = try self.saveReadVerified(bak);
        return .{ .data = d, .from_backup = true };
    }

    fn saveReadVerified(self: *Vfs, name: []const u8) ![]u8 {
        const dir = try self.saveDir();
        const raw = dir.readFileAlloc(self.io, name, self.gpa, .unlimited) catch |e| switch (e) {
            error.FileNotFound => return error.NotFound,
            else => return e,
        };
        defer self.gpa.free(raw);
        return verifySave(self.gpa, raw);
    }

    pub fn saveExists(self: *Vfs, raw_name: []const u8) bool {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const name = normalize(raw_name, &buf) catch return false;
        const dir = self.saveDir() catch return false;
        _ = dir.statFile(self.io, name, .{}) catch return false;
        return true;
    }

    pub fn saveRemove(self: *Vfs, raw_name: []const u8) !void {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const name = try normalize(raw_name, &buf);
        const dir = try self.saveDir();
        dir.deleteFile(self.io, name) catch |e| switch (e) {
            error.FileNotFound => {},
            else => return e,
        };
        var bak_buf: [600]u8 = undefined;
        const bak = try std.fmt.bufPrint(&bak_buf, "{s}.bak", .{name});
        dir.deleteFile(self.io, bak) catch {};
    }

    pub fn saveList(self: *Vfs, alloc: std.mem.Allocator, raw_dir: []const u8) ![][]const u8 {
        self.lockSaves();
        defer self.unlockSaves();
        var buf: [512]u8 = undefined;
        const path = try normalize(raw_dir, &buf);
        const dir = try self.saveDir();
        var sub = (if (path.len == 0) dir.openDir(self.io, ".", .{ .iterate = true }) else dir.openDir(self.io, path, .{ .iterate = true })) catch return &.{};
        defer sub.close(self.io);
        var out: std.ArrayList([]const u8) = .empty;
        var it = sub.iterate();
        while (try it.next(self.io)) |e| {
            if (e.kind != .file) continue;
            if (std.mem.endsWith(u8, e.name, ".tmp") or std.mem.endsWith(u8, e.name, ".bak")) continue;
            try out.append(alloc, try alloc.dupe(u8, e.name));
        }
        std.mem.sort([]const u8, out.items, {}, struct {
            fn lt(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.lt);
        return out.toOwnedSlice(alloc);
    }
};

/// Validate a "MOONSAVE1 crc len\n" header and return a copy of the payload.
pub fn verifySave(gpa: std.mem.Allocator, raw: []const u8) ![]u8 {
    const nl = std.mem.indexOfScalar(u8, raw, '\n') orelse return error.ReadFailed;
    var it = std.mem.tokenizeScalar(u8, raw[0..nl], ' ');
    const magic = it.next() orelse return error.ReadFailed;
    if (!std.mem.eql(u8, magic, "MOONSAVE1")) return error.ReadFailed;
    const crc = std.fmt.parseInt(u32, it.next() orelse return error.ReadFailed, 16) catch return error.ReadFailed;
    const len = std.fmt.parseInt(usize, it.next() orelse return error.ReadFailed, 10) catch return error.ReadFailed;
    const payload = raw[nl + 1 ..];
    if (payload.len != len or std.hash.Crc32.hash(payload) != crc) return error.ReadFailed;
    return gpa.dupe(u8, payload);
}

/// Normalize a game path: forward slashes, no leading "./" or "/", no "..".
pub fn normalize(path: []const u8, buf: []u8) ![]const u8 {
    if (path.len > buf.len) return error.InvalidPath;
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, path, "/\\");
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) return error.InvalidPath;
        if (n > 0) {
            buf[n] = '/';
            n += 1;
        }
        @memcpy(buf[n .. n + part.len], part);
        n += part.len;
    }
    return buf[0..n];
}

fn parsePakIndex(gpa: std.mem.Allocator, data: []const u8, index: *std.StringHashMapUnmanaged(PakEntry)) !void {
    if (data.len < 12 or !std.mem.eql(u8, data[0..4], pak_magic)) return error.BadPak;
    const version = std.mem.readInt(u32, data[4..8], .little);
    if (version != 1) return error.BadPak;
    const count = std.mem.readInt(u32, data[8..12], .little);
    var pos: usize = 12;
    for (0..count) |_| {
        if (pos + 2 > data.len) return error.BadPak;
        const nlen = std.mem.readInt(u16, data[pos..][0..2], .little);
        pos += 2;
        if (pos + nlen + 16 > data.len) return error.BadPak;
        const name = try gpa.dupe(u8, data[pos .. pos + nlen]);
        pos += nlen;
        const off = std.mem.readInt(u64, data[pos..][0..8], .little);
        const size = std.mem.readInt(u64, data[pos + 8 ..][0..8], .little);
        pos += 16;
        if (off + size > data.len) return error.BadPak;
        try index.put(gpa, name, .{ .offset = off, .size = size });
    }
}

// ---------------------------------------------------------------- pak writer
const PakFile = struct { name: []const u8, data: []const u8 };

fn collect(gpa: std.mem.Allocator, io: Io, dir: Dir, prefix: []const u8, out: *std.ArrayList(PakFile)) !void {
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (e.name.len > 0 and e.name[0] == '.') continue;
        const rel = if (prefix.len == 0) try gpa.dupe(u8, e.name) else try std.fmt.allocPrint(gpa, "{s}/{s}", .{ prefix, e.name });
        switch (e.kind) {
            .directory => {
                var sub = try dir.openDir(io, e.name, .{ .iterate = true });
                defer sub.close(io);
                try collect(gpa, io, sub, rel, out);
                gpa.free(rel);
            },
            .file => {
                const data = try dir.readFileAlloc(io, e.name, gpa, .unlimited);
                try out.append(gpa, .{ .name = rel, .data = data });
            },
            else => gpa.free(rel),
        }
    }
}

/// Build a pak archive from a directory. Caller frees.
pub fn buildPak(gpa: std.mem.Allocator, io: Io, src_dir: []const u8) ![]u8 {
    var dir = try Dir.cwd().openDir(io, src_dir, .{ .iterate = true });
    defer dir.close(io);
    var files: std.ArrayList(PakFile) = .empty;
    defer {
        for (files.items) |f| {
            gpa.free(f.name);
            gpa.free(f.data);
        }
        files.deinit(gpa);
    }
    try collect(gpa, io, dir, "", &files);

    var header_size: usize = 12;
    for (files.items) |f| header_size += 2 + f.name.len + 16;
    var total = header_size;
    for (files.items) |f| total += f.data.len;

    const out = try gpa.alloc(u8, total);
    @memcpy(out[0..4], pak_magic);
    std.mem.writeInt(u32, out[4..8], 1, .little);
    std.mem.writeInt(u32, out[8..12], @intCast(files.items.len), .little);
    var pos: usize = 12;
    var data_pos: usize = header_size;
    for (files.items) |f| {
        std.mem.writeInt(u16, out[pos..][0..2], @intCast(f.name.len), .little);
        pos += 2;
        @memcpy(out[pos .. pos + f.name.len], f.name);
        pos += f.name.len;
        std.mem.writeInt(u64, out[pos..][0..8], data_pos, .little);
        std.mem.writeInt(u64, out[pos + 8 ..][0..8], f.data.len, .little);
        pos += 16;
        @memcpy(out[data_pos .. data_pos + f.data.len], f.data);
        data_pos += f.data.len;
    }
    return out;
}

/// Write `exe_path ++ pak ++ trailer` to `out_path`.
pub fn fuse(gpa: std.mem.Allocator, io: Io, exe_path: []const u8, game_dir: []const u8, out_path: []const u8) !void {
    const exe = try Dir.cwd().readFileAlloc(io, exe_path, gpa, .unlimited);
    defer gpa.free(exe);
    const pak = try buildPak(gpa, io, game_dir);
    defer gpa.free(pak);
    var trailer: [16]u8 = undefined;
    std.mem.writeInt(u64, trailer[0..8], pak.len, .little);
    @memcpy(trailer[8..16], fuse_magic);
    var file = try Dir.cwd().createFile(io, out_path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, exe);
    try file.writeStreamingAll(io, pak);
    try file.writeStreamingAll(io, &trailer);
}

test "normalize" {
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("a/b/c.png", try normalize("./a\\b//c.png", &buf));
    try std.testing.expectEqualStrings("x.lua", try normalize("/x.lua", &buf));
    try std.testing.expectError(error.InvalidPath, normalize("../etc/passwd", &buf));
}

test "pak index roundtrip" {
    const gpa = std.testing.allocator;
    // hand-built pak with two files
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);
    const names = [_][]const u8{ "a.txt", "dir/b.txt" };
    const datas = [_][]const u8{ "hello", "world!" };
    var header: usize = 12;
    for (names) |n| header += 2 + n.len + 16;
    try buf.appendSlice(gpa, pak_magic);
    var tmp: [8]u8 = undefined;
    std.mem.writeInt(u32, tmp[0..4], 1, .little);
    try buf.appendSlice(gpa, tmp[0..4]);
    std.mem.writeInt(u32, tmp[0..4], names.len, .little);
    try buf.appendSlice(gpa, tmp[0..4]);
    var off: u64 = header;
    for (names, datas) |n, d| {
        std.mem.writeInt(u16, tmp[0..2], @intCast(n.len), .little);
        try buf.appendSlice(gpa, tmp[0..2]);
        try buf.appendSlice(gpa, n);
        std.mem.writeInt(u64, tmp[0..8], off, .little);
        try buf.appendSlice(gpa, &tmp);
        std.mem.writeInt(u64, tmp[0..8], d.len, .little);
        try buf.appendSlice(gpa, &tmp);
        off += d.len;
    }
    for (datas) |d| try buf.appendSlice(gpa, d);

    var vfs = Vfs.init(gpa, std.testing.io);
    defer vfs.deinit();
    try vfs.mountPakData(try gpa.dupe(u8, buf.items));
    const a = try vfs.read("a.txt");
    defer gpa.free(a);
    try std.testing.expectEqualStrings("hello", a);
    const b = try vfs.read("./dir/b.txt");
    defer gpa.free(b);
    try std.testing.expectEqualStrings("world!", b);
    try std.testing.expect(vfs.isDir("dir"));
    try std.testing.expectError(error.NotFound, vfs.read("missing"));
    const entries = try vfs.list(gpa, "");
    defer {
        for (entries) |e| gpa.free(e.name);
        gpa.free(entries);
    }
    try std.testing.expectEqual(@as(usize, 2), entries.len);
}

test "save checksum" {
    const gpa = std.testing.allocator;
    const good = "MOONSAVE1 " ++ "3610a686" ++ " 5\nhello";
    const d = try verifySave(gpa, good);
    defer gpa.free(d);
    try std.testing.expectEqualStrings("hello", d);
    try std.testing.expectError(error.ReadFailed, verifySave(gpa, "MOONSAVE1 3610a686 5\nhellx"));
}
