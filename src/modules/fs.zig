//! moon.fs — read game files (through the VFS) and write saves (atomic, checksummed, with backup).
const std = @import("std");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const web = @import("../core/web.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const vm = @import("../lua/vm.zig");
const jobs = @import("../core/jobs.zig");

pub const lua_name = "fs";

pub const lua_api = .{
    .read = read,
    .exists = exists,
    .is_dir = isDir,
    .list = list,
    .write_save = writeSave,
    .write_save_async = writeSaveAsync,
    .read_save = readSave,
    .save_exists = saveExists,
    .remove_save = removeSave,
    .list_saves = listSaves,
    .write_raw = writeRaw,
    .read_raw = readRaw,
    .save_dir = saveDir,
    .write_game = writeGame,
    .mount = mount,
};

pub const lua_docs = .{
    .read = .{ "path: string", "string?, string?", "Contents of a game file, or nil and an error message." },
    .exists = .{ "path: string", "boolean", "A game file or directory exists." },
    .is_dir = .{ "path: string", "boolean", "Path is a directory." },
    .list = .{ "dir?: string", "{name: string, dir: boolean}[]", "Entries of a game directory (merged over all mounts, sorted)." },
    .write_save = .{ "name: string, data: string", "boolean, string?", "Atomically write a save file (checksummed; the previous version is kept as .bak)." },
    .write_save_async = .{ "name: string, data: string, callback?: fun(ok: boolean, err?: string)", "integer", "write_save on a background thread (no hitch for big saves); `callback(ok, err)` runs at the start of a later tick. Saves still queued at exit are written before the program ends. Returns the job id." },
    .read_save = .{ "name: string", "string?, boolean|string", "Read a save: data and whether it came from the backup, or nil and an error." },
    .save_exists = .{ "name: string", "boolean", "Save file exists." },
    .remove_save = .{ "name: string", "", "Delete a save (and its backup)." },
    .list_saves = .{ "dir?: string", "string[]", "Save file names in a save sub-directory." },
    .write_raw = .{ "name: string, data: string", "boolean, string?", "Write a plain file into the save directory (settings, exports)." },
    .read_raw = .{ "name: string", "string?", "Read a plain file from the save directory." },
    .save_dir = .{ "", "string?", "Absolute path of the save directory." },
    .write_game = .{ "path: string, data: string", "boolean, string?", "Development tools: write a file into the game folder (not for packed games or the web)." },
    .mount = .{ "path: string", "boolean, string?", "Mount a sub-folder of the game folder over the game (mods): its files win from now on." },
};

fn writeGame(l: *c.State, path: []const u8, data: []const u8) bind.Pushed {
    if (engine.is_web) {
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, "not available on the web");
        return .{ .n = 2 };
    }
    engine.vfs.writeGameFile(path, data) catch |e| {
        c.lua_pushboolean(l, 0);
        bind.pushFmt(l, "cannot write '{s}': {s}", .{ path, @errorName(e) });
        return .{ .n = 2 };
    };
    c.lua_pushboolean(l, 1);
    return .{ .n = 1 };
}

fn mount(l: *c.State, path: []const u8) bind.Pushed {
    engine.vfs.mountSub(path) catch |e| {
        c.lua_pushboolean(l, 0);
        bind.pushFmt(l, "cannot mount '{s}': {s}", .{ path, @errorName(e) });
        return .{ .n = 2 };
    };
    c.lua_pushboolean(l, 1);
    return .{ .n = 1 };
}

fn read(l: *c.State, path: []const u8) bind.Pushed {
    const data = engine.vfs.read(path) catch |e| {
        c.lua_pushnil(l);
        bind.pushFmt(l, "cannot read '{s}': {s}", .{ path, @errorName(e) });
        return .{ .n = 2 };
    };
    defer engine.gpa.free(data);
    bind.pushStr(l, data);
    return .{ .n = 1 };
}

fn exists(path: []const u8) bool {
    return engine.vfs.exists(path);
}

fn isDir(path: []const u8) bool {
    return engine.vfs.isDir(path);
}

fn list(l: *c.State, dir: ?[]const u8) !bind.Pushed {
    var arena_state = std.heap.ArenaAllocator.init(engine.gpa);
    defer arena_state.deinit();
    const entries = try engine.vfs.list(arena_state.allocator(), dir orelse "");
    c.lua_createtable(l, @intCast(entries.len), 0);
    for (entries, 0..) |e, i| {
        c.lua_createtable(l, 0, 2);
        bind.setStr(l, -1, "name", e.name);
        bind.setBool(l, -1, "dir", e.is_dir);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}

fn writeSave(l: *c.State, name: []const u8, data: []const u8) bind.Pushed {
    engine.vfs.saveWrite(name, data) catch |e| {
        log.err("save '{s}' failed: {s}", .{ name, @errorName(e) });
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, @errorName(e));
        return .{ .n = 2 };
    };
    web.syncSaves();
    c.lua_pushboolean(l, 1);
    return .{ .n = 1 };
}

const SaveJob = struct {
    job: jobs.Job,
    name: []u8,
    data: []u8,
    err: ?anyerror = null,
    callback: bind.Ref = .{},

    fn destroy(s: *SaveJob) void {
        engine.gpa.free(s.name);
        engine.gpa.free(s.data);
        engine.gpa.destroy(s);
    }
};

fn saveWork(job: *jobs.Job) void {
    const s: *SaveJob = @fieldParentPtr("job", job);
    engine.vfs.saveWrite(s.name, s.data) catch |e| {
        s.err = e;
    };
}

fn saveDeliver(job: *jobs.Job, maybe_l: ?*c.State) anyerror!void {
    const s: *SaveJob = @fieldParentPtr("job", job);
    const l = maybe_l orelse {
        s.destroy();
        return;
    };
    defer {
        s.callback.release(l);
        s.destroy();
    }
    if (s.err) |e| log.err("save '{s}' failed: {s}", .{ s.name, @errorName(e) }) else web.syncSaves();
    if (!s.callback.valid()) return;
    _ = s.callback.push(l);
    c.lua_pushboolean(l, @intFromBool(s.err == null));
    if (s.err) |e| bind.pushStr(l, @errorName(e)) else c.lua_pushnil(l);
    try vm.pcall(l, 2, 0);
}

fn writeSaveAsync(l: *c.State, name: []const u8, data: []const u8, cb: bind.Index) !c.Integer {
    const a = engine.gpa;
    const s = try a.create(SaveJob);
    s.* = .{ .job = .{ .work = saveWork, .deliver = saveDeliver, .must_finish = true }, .name = &.{}, .data = &.{} };
    errdefer a.destroy(s);
    s.name = try a.dupe(u8, name);
    errdefer a.free(s.name);
    s.data = try a.dupe(u8, data);
    errdefer a.free(s.data);
    switch (c.lua_type(l, cb.idx)) {
        c.TFUNCTION => s.callback = bind.Ref.create(l, cb.idx),
        c.TNIL, c.TNONE => {},
        else => return bind.fail("fs.write_save_async: callback must be a function", .{}),
    }
    return @intCast(jobs.submit(&s.job));
}

fn readSave(l: *c.State, name: []const u8) bind.Pushed {
    const r = engine.vfs.saveRead(name) catch |e| {
        c.lua_pushnil(l);
        bind.pushStr(l, @errorName(e));
        return .{ .n = 2 };
    };
    defer engine.gpa.free(r.data);
    if (r.from_backup) log.warn("save '{s}' was corrupt or missing; restored from backup", .{name});
    bind.pushStr(l, r.data);
    c.lua_pushboolean(l, @intFromBool(r.from_backup));
    return .{ .n = 2 };
}

fn saveExists(name: []const u8) bool {
    return engine.vfs.saveExists(name);
}

fn removeSave(name: []const u8) !void {
    try engine.vfs.saveRemove(name);
    web.syncSaves();
}

fn listSaves(l: *c.State, dir: ?[]const u8) !bind.Pushed {
    var arena_state = std.heap.ArenaAllocator.init(engine.gpa);
    defer arena_state.deinit();
    const names = try engine.vfs.saveList(arena_state.allocator(), dir orelse "");
    c.lua_createtable(l, @intCast(names.len), 0);
    for (names, 0..) |n, i| {
        bind.pushStr(l, n);
        c.lua_rawseti(l, -2, @intCast(i + 1));
    }
    return .{ .n = 1 };
}

fn writeRaw(l: *c.State, name: []const u8, data: []const u8) bind.Pushed {
    engine.vfs.saveWriteRaw(name, data) catch |e| {
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, @errorName(e));
        return .{ .n = 2 };
    };
    web.syncSaves();
    c.lua_pushboolean(l, 1);
    return .{ .n = 1 };
}

fn readRaw(l: *c.State, name: []const u8) bind.Pushed {
    const data = engine.vfs.saveReadRaw(name) catch {
        c.lua_pushnil(l);
        return .{ .n = 1 };
    };
    defer engine.gpa.free(data);
    bind.pushStr(l, data);
    return .{ .n = 1 };
}

fn saveDir() ?[]const u8 {
    return engine.vfs.save_root;
}
