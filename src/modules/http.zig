//! moon.http — asynchronous HTTP(S) requests. The callback runs at the start of a later tick, never
//! in the middle of one, and results arrive in request order.
//!
//!   moon.http.get("https://example.com/news.json", function(res)
//!     if res.ok then show(moon.json.decode(res.body)) else print(res.status, res.error) end
//!   end)
//!   moon.http.post(url, { score = 120 }, function(res) ... end)       -- tables are sent as JSON
//!   moon.http.request({ url = url, method = "PUT", headers = { ["x-key"] = k }, body = s,
//!                       decode = "json" }, cb)                          -- res.data = decoded body
//!   moon.timer.script(function(wait) local res = wait.await(moon.http.get, url) end)
//!
//! Desktop: std.http.Client on a worker thread (TLS included). Web: the browser's fetch (CORS rules
//! apply). With --record the responses are stored in the recording, and --replay feeds them back
//! without touching the network, so replays of online games stay deterministic.
const std = @import("std");
const engine = @import("../core/engine.zig");
const jobs = @import("../core/jobs.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const vm = @import("../lua/vm.zig");
const json = @import("json.zig");
const pack = @import("pack.zig");
const input = @import("input.zig");

pub const lua_name = "http";

pub const lua_api = .{
    .request = request,
    .get = get,
    .post = post,
    .pending = pendingCount,
};

pub const lua_docs = .{
    .request = .{ "opts: {url: string, method?: string, headers?: table<string, string>, body?: string, json?: any, decode?: 'json'}, callback?: fun(res: {ok: boolean, status: integer, body: string, data?: any, error?: string, id: integer})", "integer", "Start a request; `callback(res)` runs at the start of a later tick. `json` sends a value as a JSON body; `decode = 'json'` fills res.data. Returns the request id." },
    .get = .{ "url: string, callback?: fun(res: table)", "integer", "GET request (see request)." },
    .post = .{ "url: string, body: string|table, callback?: fun(res: table)", "integer", "POST a string, or a table as JSON (see request)." },
    .pending = .{ "", "integer", "Requests (and other background jobs) not delivered yet." },
};

const Request = struct {
    job: jobs.Job,
    method: std.http.Method,
    url: [:0]u8,
    body: ?[]u8 = null,
    content_type: ?[]u8 = null,
    headers: []std.http.Header = &.{},
    decode_json: bool = false,
    callback: bind.Ref = .{},
    // result (written by the worker / JS callback, read on the main thread after completion)
    status: u16 = 0,
    response: []u8 = &.{},
    err: ?[]u8 = null,
    replayed: ?[]const u8 = null,

    fn destroy(r: *Request) void {
        const a = engine.gpa;
        a.free(r.url);
        if (r.body) |b| a.free(b);
        if (r.content_type) |ct| a.free(ct);
        for (r.headers) |h| {
            a.free(h.name);
            a.free(h.value);
        }
        a.free(r.headers);
        a.free(r.response);
        if (r.err) |e| a.free(e);
        a.destroy(r);
    }

    fn fail(r: *Request, comptime fmt: []const u8, args: anytype) void {
        r.err = std.fmt.allocPrint(engine.gpa, fmt, args) catch null;
    }
};

// ---------------------------------------------------------------- desktop worker

fn work(job: *jobs.Job) void {
    const r: *Request = @fieldParentPtr("job", job);
    if (engine.is_web) return;
    var client: std.http.Client = .{ .allocator = engine.gpa, .io = engine.io };
    defer client.deinit();
    var out: std.Io.Writer.Allocating = .init(engine.gpa);
    defer out.deinit();
    const res = client.fetch(.{
        .location = .{ .url = r.url },
        .method = r.method,
        .payload = r.body,
        .extra_headers = r.headers,
        .headers = .{
            .user_agent = .{ .override = "moon2d" },
            .content_type = if (r.content_type) |ct| .{ .override = ct } else .default,
        },
        .response_writer = &out.writer,
    }) catch |e| {
        r.fail("{s}", .{@errorName(e)});
        return;
    };
    r.status = @intFromEnum(res.status);
    r.response = out.toOwnedSlice() catch &.{};
}

// ---------------------------------------------------------------- web (fetch)

extern fn moon_http_fetch(id: u32, method: [*:0]const u8, url: [*:0]const u8, headers_json: [*:0]const u8, body: ?[*]const u8, body_len: u32) void;

/// Called from src/web/moon_lib.js when a fetch finishes.
export fn moon_http_done(id: u32, status: c_int, data: ?[*]const u8, len: u32, err: ?[*:0]const u8) void {
    if (!engine.is_web) return;
    const r: *Request = @ptrFromInt(id);
    r.status = @intCast(@max(status, 0));
    if (data) |d| r.response = engine.gpa.dupe(u8, d[0..len]) catch &.{};
    if (err) |e| r.fail("{s}", .{std.mem.span(e)});
    jobs.complete(&r.job);
}

fn startWeb(r: *Request) void {
    if (!engine.is_web) return;
    // headers as "name\nvalue\n..." (header text cannot contain line breaks)
    var hdr: std.ArrayList(u8) = .empty;
    defer hdr.deinit(engine.gpa);
    if (r.content_type) |ct| hdr.print(engine.gpa, "content-type\n{s}\n", .{ct}) catch {};
    for (r.headers) |h| hdr.print(engine.gpa, "{s}\n{s}\n", .{ h.name, h.value }) catch {};
    hdr.append(engine.gpa, 0) catch {};
    const body = r.body orelse &.{};
    moon_http_fetch(@intCast(@intFromPtr(r)), @tagName(r.method), r.url.ptr, @ptrCast(hdr.items.ptr), if (body.len > 0) body.ptr else null, @intCast(body.len));
}

// ---------------------------------------------------------------- delivery (main thread)

fn deliver(job: *jobs.Job, maybe_l: ?*c.State) anyerror!void {
    const r: *Request = @fieldParentPtr("job", job);
    const l = maybe_l orelse {
        r.destroy();
        return;
    };
    defer {
        r.callback.release(l);
        r.destroy();
    }
    const top = c.lua_gettop(l);
    defer c.lua_settop(l, top);

    if (r.replayed) |bytes| {
        pack.decodeBytes(l, bytes) catch c.lua_newtable(l);
    } else {
        c.lua_createtable(l, 0, 6);
        const t = c.lua_gettop(l);
        const ok = r.err == null and r.status >= 200 and r.status < 300;
        bind.setInt(l, t, "id", @intCast(r.job.seq));
        bind.setInt(l, t, "status", r.status);
        bind.setStr(l, t, "body", r.response);
        var good = ok;
        if (r.err) |e| bind.setStr(l, t, "error", e);
        if (r.decode_json and r.err == null and r.response.len > 0) {
            if (json.decodeInto(l, r.response)) {
                c.lua_setfield(l, t, "data");
            } else |_| {
                bind.setStr(l, t, "error", "response is not valid JSON");
                good = false;
            }
        }
        bind.setBool(l, t, "ok", good);
        if (input.isRecording()) {
            if (pack.encodeToBuffer(l, t, true)) |bytes| input.recordEvent("http", r.job.seq, bytes) else |_| {}
        }
    }
    if (!r.callback.valid()) return;
    const res = c.lua_gettop(l);
    _ = r.callback.push(l);
    c.lua_pushvalue(l, res);
    try vm.pcall(l, 1, 0);
}

// ---------------------------------------------------------------- Lua API

fn parseMethod(s: []const u8) ?std.http.Method {
    var buf: [16]u8 = undefined;
    if (s.len > buf.len) return null;
    return std.meta.stringToEnum(std.http.Method, std.ascii.upperString(&buf, s));
}

fn start(l: *c.State, opts_idx: c_int, cb_idx: ?c_int) !c.Integer {
    const a = engine.gpa;
    const o = c.lua_absindex(l, opts_idx);
    if (c.lua_getfield(l, o, "url") != c.TSTRING) return bind.fail("http: opts.url must be a string", .{});
    const url_arg = bind.toStr(l, -1).?;
    if (!std.mem.startsWith(u8, url_arg, "http://") and !std.mem.startsWith(u8, url_arg, "https://")) {
        return bind.fail("http: url must start with http:// or https:// (got '{s}')", .{url_arg});
    }
    const url = try a.dupeSentinel(u8, url_arg, 0);
    c.lua_pop(l, 1);
    const r = a.create(Request) catch |e| {
        a.free(url);
        return e;
    };
    // from here on the request owns url and everything else it gets: destroy() frees them
    r.* = .{ .job = .{ .work = work, .deliver = deliver }, .method = .GET, .url = url };
    var ok = false;
    defer if (!ok) {
        r.callback.release(l);
        r.destroy();
    };

    if (c.lua_getfield(l, o, "body") == c.TSTRING) {
        r.body = try a.dupe(u8, bind.toStr(l, -1).?);
    }
    c.lua_pop(l, 1);
    if (c.lua_getfield(l, o, "json") != c.TNIL) {
        if (r.body) |b| a.free(b);
        r.body = json.encodeOwned(l, -1) catch return bind.fail("http: opts.json cannot be encoded as JSON", .{});
        r.content_type = try a.dupe(u8, "application/json");
    }
    c.lua_pop(l, 1);
    if (r.body != null) r.method = .POST;
    if (c.lua_getfield(l, o, "method") == c.TSTRING) {
        const m = bind.toStr(l, -1).?;
        r.method = parseMethod(m) orelse return bind.fail("http: unknown method '{s}'", .{m});
    }
    c.lua_pop(l, 1);
    if (c.lua_getfield(l, o, "decode") == c.TSTRING) {
        r.decode_json = std.mem.eql(u8, bind.toStr(l, -1).?, "json");
    }
    c.lua_pop(l, 1);
    if (c.lua_getfield(l, o, "headers") == c.TTABLE) {
        const h = c.lua_gettop(l);
        var list: std.ArrayList(std.http.Header) = .empty;
        errdefer {
            for (list.items) |x| {
                a.free(x.name);
                a.free(x.value);
            }
            list.deinit(a);
        }
        c.lua_pushnil(l);
        while (c.lua_next(l, h) != 0) {
            defer c.lua_pop(l, 1);
            // (check the type: converting a number key in place would break lua_next)
            if (c.lua_type(l, -2) != c.TSTRING) return bind.fail("http: header names must be strings", .{});
            const name = bind.toStr(l, -2).?;
            const value = bind.toStr(l, -1) orelse return bind.fail("http: header '{s}' must be a string", .{name});
            if (std.ascii.eqlIgnoreCase(name, "content-type")) {
                if (r.content_type) |old| a.free(old);
                r.content_type = try a.dupe(u8, value);
                continue;
            }
            try list.append(a, .{ .name = try a.dupe(u8, name), .value = try a.dupe(u8, value) });
        }
        r.headers = try list.toOwnedSlice(a);
    }
    c.lua_pop(l, 1);

    if (cb_idx) |ci| {
        switch (c.lua_type(l, ci)) {
            c.TFUNCTION => r.callback = bind.Ref.create(l, ci),
            c.TNIL, c.TNONE => {},
            else => return bind.fail("http: callback must be a function", .{}),
        }
    }

    ok = true;
    if (input.isReplaying()) {
        // never touch the network in a replay: the recorded response comes back next tick
        r.job.work = null;
        r.replayed = input.replayEvent("http", jobs.peekSeq());
        if (r.replayed == null) log.warn("http: request {d} ({s}) is not in the recording", .{ jobs.peekSeq(), url });
        const seq = jobs.submit(&r.job);
        jobs.complete(&r.job);
        return @intCast(seq);
    }
    if (engine.is_web) {
        r.job.work = null;
        const seq = jobs.submit(&r.job);
        startWeb(r);
        return @intCast(seq);
    }
    return @intCast(jobs.submit(&r.job));
}

fn request(l: *c.State, opts: bind.Table, cb: bind.Index) !c.Integer {
    return start(l, opts.idx, cb.idx);
}

fn get(l: *c.State, url: []const u8, cb: bind.Index) !c.Integer {
    c.lua_createtable(l, 0, 1);
    bind.setStr(l, -1, "url", url);
    return start(l, -1, cb.idx);
}

fn post(l: *c.State, url: []const u8, body: bind.Any, cb: bind.Index) !c.Integer {
    c.lua_createtable(l, 0, 2);
    bind.setStr(l, -1, "url", url);
    switch (c.lua_type(l, body.idx)) {
        c.TSTRING => {
            c.lua_pushvalue(l, body.idx);
            c.lua_setfield(l, -2, "body");
        },
        c.TTABLE => {
            c.lua_pushvalue(l, body.idx);
            c.lua_setfield(l, -2, "json");
        },
        else => return bind.fail("http.post: body must be a string or a table", .{}),
    }
    return start(l, -1, cb.idx);
}

fn pendingCount() c.Integer {
    return @intCast(jobs.pending());
}
