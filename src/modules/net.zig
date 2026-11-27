//! moon.net — connections that carry moon.pack values: WebSocket (desktop client, server peers,
//! browser), an in-process loopback, and room VMs on their own threads (server side).
//!
//!   local c = moon.net.connect("ws://127.0.0.1:7777/ws")      -- "open" / "close" events follow
//!   moon.net.send(c, { t = "hello", name = "Ada" })
//!   for _, ev in ipairs(moon.net.poll()) do                   -- once per tick
//!     if ev.type == "message" then handle(ev.conn, ev.data) end
//!   end
//!   local client, server = moon.net.loopback()                 -- both ends in this process
//!   moon.net.sim(nil, { latency = 80, jitter = 20, loss = 0.02 })   -- test bad networks
//!
//! Every VM has an inbox; events wait there (with their simulated delivery time) until poll() at
//! the start of a tick, so network input is consumed at a deterministic point of the simulation.
//! WebSocket is reliable and ordered; `loss` applies only to sends marked unreliable.
//! Servers (moon2d serve): listen(port) accepts WebSocket peers into the main VM's inbox;
//! room_start(kind, args) runs server/rooms/<kind>.lua in a new VM on its own thread, and
//! assign(conn, room) routes a peer's events there.
const std = @import("std");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");
const vm = @import("../lua/vm.zig");
const pack = @import("pack.zig");

pub const lua_name = "net";

pub const lua_api = .{
    .connect = connect,
    .listen = listen,
    .loopback = loopback,
    .send = send,
    .close = close,
    .poll = poll,
    .sim = sim,
    .stats = stats,
    .assign = assign,
    .room_start = roomStart,
    .room_send = roomSend,
    .room_stop = roomStop,
    .room_id = roomId,
    .lobby_send = lobbySend,
    .now = now,
    .http_serve = httpServe,
    .respond = respond,
    .static = staticMount,
};

pub const lua_docs = .{
    .connect = .{ "url: string, opts?: {latency?: number, jitter?: number}", "integer", "Open a WebSocket connection (ws:// or wss:// on the web); an 'open' or 'close' event follows. Returns the connection id." },
    .listen = .{ "port: integer, opts?: {host?: string}", "boolean, string?", "Server: accept WebSocket peers (path /ws) on a port; their events arrive in this VM's inbox. Desktop only." },
    .loopback = .{ "", "integer, integer", "Two connected ends inside this process (client, server): listen-server games and tests." },
    .send = .{ "conn: integer, value: any, opts?: {unreliable?: boolean}", "boolean", "Send a value (moon.pack encoded). Unreliable sends may be dropped by the network simulator." },
    .close = .{ "conn: integer", "", "Close a connection (a 'close' event reaches the other side)." },
    .poll = .{ "", "{type: 'open'|'message'|'close'|'room', conn: integer, data?: any, reason?: string, from?: integer}[]", "Events delivered to this VM since the last poll (in arrival order)." },
    .sim = .{ "conn: integer?, opts: {latency?: number, jitter?: number, loss?: number}", "", "Network simulation (milliseconds; loss 0..1 of unreliable messages) for one connection's incoming events, or the default for new ones with nil." },
    .stats = .{ "conn: integer", "{bytes_in: integer, bytes_out: integer, msgs_in: integer, msgs_out: integer, open: boolean}?", "Traffic counters of a connection." },
    .assign = .{ "conn: integer, room: integer", "boolean", "Server: route a connection's future events to a room VM (0 = back to the main VM)." },
    .room_start = .{ "kind: string, args?: any", "integer", "Server: run server/rooms/<kind>.lua in a new Lua VM on its own thread. Returns the room id." },
    .room_send = .{ "room: integer, value: any", "boolean", "Main VM to room: a 'room' event with the value." },
    .room_stop = .{ "room: integer", "", "Stop a room VM (its thread ends after the current tick)." },
    .room_id = .{ "", "integer", "This VM's room id (0 in the main VM)." },
    .lobby_send = .{ "value: any", "boolean", "Room to main VM: a 'room' event with `from` = this room's id." },
    .now = .{ "", "number", "Monotonic time in seconds (for round-trip measurements)." },
    .http_serve = .{ "on: boolean", "", "Server: hand plain HTTP requests on the listening port to this VM as 'http' events (moon.server does this for server/routes)." },
    .respond = .{ "request: integer, status: integer, body?: string, headers?: table<string, string>", "boolean", "Answer an 'http' event (its conn is the request id)." },
    .static = .{ "prefix: string, dir: string", "", "Server: serve files under a URL prefix from a directory on disk, natively (e.g. '/play/' -> the web build). index.html for directories." },
};

/// Threads exist on desktop and servers only (the web build is single-threaded).
fn spawnThread(config: std.Thread.SpawnConfig, comptime f: anytype, args: anytype) !std.Thread {
    if (comptime @import("builtin").single_threaded) {
        return error.ThreadsUnavailable;
    } else {
        return std.Thread.spawn(config, f, args);
    }
}

// ---------------------------------------------------------------- inboxes

const Kind = enum { open, message, close, room, http };

const Event = struct {
    kind: Kind,
    conn: u32,
    data: []u8 = &.{},
    at: i96 = 0,
};

const Inbox = struct {
    mutex: std.Io.Mutex = .init,
    events: std.ArrayList(Event) = .empty,
};

var registry_mutex: std.Io.Mutex = .init;
var inboxes: std.AutoHashMapUnmanaged(u32, *Inbox) = .empty;
var conns: std.AutoHashMapUnmanaged(u32, *Conn) = .empty;
var next_conn: u32 = 1;
var default_sim: Sim = .{};

/// This VM's inbox: 0 for the main VM, the room id in room threads.
threadlocal var my_inbox: u32 = 0;

fn nowNs() i96 {
    return std.Io.Timestamp.now(engine.io, .awake).nanoseconds;
}

fn inbox(id: u32) ?*Inbox {
    const io = engine.io;
    registry_mutex.lockUncancelable(io);
    defer registry_mutex.unlock(io);
    if (inboxes.get(id)) |b| return b;
    const b = engine.gpa.create(Inbox) catch return null;
    b.* = .{};
    inboxes.put(engine.gpa, id, b) catch {
        engine.gpa.destroy(b);
        return null;
    };
    return b;
}

fn push(to: u32, ev: Event) void {
    const b = inbox(to) orelse {
        engine.gpa.free(ev.data);
        return;
    };
    const io = engine.io;
    b.mutex.lockUncancelable(io);
    defer b.mutex.unlock(io);
    b.events.append(engine.gpa, ev) catch engine.gpa.free(ev.data);
}

// ---------------------------------------------------------------- connections

const Sim = struct { latency_ms: f64 = 0, jitter_ms: f64 = 0, loss: f64 = 0 };

const ConnKind = enum { loopback, ws_client, ws_peer, web };

const Conn = struct {
    id: u32,
    kind: ConnKind,
    owner: std.atomic.Value(u32) = .init(0),
    peer: u32 = 0,
    sim: Sim = .{},
    last_at: i96 = 0,
    open: std.atomic.Value(bool) = .init(true),
    /// no thread uses the connection any more (its I/O thread ended, or it never had one)
    done: std.atomic.Value(bool) = .init(true),
    /// this side knows it is closed (closed it, or polled its close event): safe to free once done
    finished: bool = false,
    write_mutex: std.Io.Mutex = .init,
    stream: ?std.Io.net.Stream = null,
    write_buf: [16 * 1024]u8 = undefined,
    writer: ?std.Io.net.Stream.Writer = null,
    ws: ?std.http.Server.WebSocket = null,
    thread: ?std.Thread = null,
    bytes_in: std.atomic.Value(usize) = .init(0),
    bytes_out: std.atomic.Value(usize) = .init(0),
    msgs_in: std.atomic.Value(usize) = .init(0),
    msgs_out: std.atomic.Value(usize) = .init(0),
    prng: std.Random.DefaultPrng = .init(0x6d6f6f6e),
};

fn newConn(kind: ConnKind, owner: u32) !*Conn {
    const io = engine.io;
    const cn = try engine.gpa.create(Conn);
    registry_mutex.lockUncancelable(io);
    defer registry_mutex.unlock(io);
    cn.* = .{ .id = next_conn, .kind = kind, .sim = default_sim };
    cn.owner.store(owner, .release);
    cn.prng = .init(@as(u64, next_conn) *% 0x9e3779b97f4a7c15);
    next_conn += 1;
    try conns.put(engine.gpa, cn.id, cn);
    return cn;
}

fn getConn(id: u32) ?*Conn {
    const io = engine.io;
    registry_mutex.lockUncancelable(io);
    defer registry_mutex.unlock(io);
    return conns.get(id);
}

/// Queue an event for the owner of `cn`, delayed by its network simulation.
fn deliver(cn: *Conn, kind: Kind, data: []u8, unreliable: bool) void {
    var at = nowNs();
    const s = cn.sim;
    if (unreliable and s.loss > 0 and cn.prng.random().float(f64) < s.loss) {
        engine.gpa.free(data);
        return;
    }
    if (s.latency_ms > 0 or s.jitter_ms > 0) {
        const j = (cn.prng.random().float(f64) * 2 - 1) * s.jitter_ms;
        const ms = @max(0, s.latency_ms + j);
        at += @intFromFloat(ms * std.time.ns_per_ms);
    }
    // reliable channels keep their order even with jitter
    if (at < cn.last_at) at = cn.last_at;
    cn.last_at = at;
    if (kind == .message) {
        _ = cn.msgs_in.fetchAdd(1, .monotonic);
        _ = cn.bytes_in.fetchAdd(data.len, .monotonic);
    }
    push(cn.owner.load(.acquire), .{ .kind = kind, .conn = cn.id, .data = data, .at = at });
}

fn deliverClose(cn: *Conn, reason: []const u8) void {
    if (!cn.open.swap(false, .acq_rel)) return;
    deliver(cn, .close, engine.gpa.dupe(u8, reason) catch &.{}, false);
}

// ---------------------------------------------------------------- WebSocket client (desktop)

const Url = struct { host: []const u8, port: u16, path: []const u8, tls: bool };

fn parseUrl(url: []const u8) ?Url {
    var rest = url;
    var tls = false;
    if (std.mem.startsWith(u8, rest, "ws://")) {
        rest = rest[5..];
    } else if (std.mem.startsWith(u8, rest, "wss://")) {
        rest = rest[6..];
        tls = true;
    } else return null;
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
    const hostport = rest[0..slash];
    const path = if (slash < rest.len) rest[slash..] else "/";
    var host = hostport;
    var port: u16 = if (tls) 443 else 80;
    if (std.mem.lastIndexOfScalar(u8, hostport, ':')) |colon| {
        host = hostport[0..colon];
        port = std.fmt.parseInt(u16, hostport[colon + 1 ..], 10) catch return null;
    }
    return .{ .host = host, .port = port, .path = path, .tls = tls };
}

fn writeFrame(cn: *Conn, data: []const u8, opcode: u8, masked: bool) !void {
    const w = &(cn.writer orelse return error.NotConnected).interface;
    var hdr: [14]u8 = undefined;
    var n: usize = 2;
    hdr[0] = 0x80 | opcode;
    const mask_bit: u8 = if (masked) 0x80 else 0;
    if (data.len < 126) {
        hdr[1] = mask_bit | @as(u8, @intCast(data.len));
    } else if (data.len <= 0xffff) {
        hdr[1] = mask_bit | 126;
        std.mem.writeInt(u16, hdr[2..4], @intCast(data.len), .big);
        n = 4;
    } else {
        hdr[1] = mask_bit | 127;
        std.mem.writeInt(u64, hdr[2..10], data.len, .big);
        n = 10;
    }
    try w.writeAll(hdr[0..n]);
    if (masked) {
        var key: [4]u8 = undefined;
        cn.prng.random().bytes(&key);
        try w.writeAll(&key);
        var chunk: [4096]u8 = undefined;
        var off: usize = 0;
        while (off < data.len) {
            const len = @min(chunk.len, data.len - off);
            for (0..len) |i| chunk[i] = data[off + i] ^ key[(off + i) % 4];
            try w.writeAll(chunk[0..len]);
            off += len;
        }
    } else try w.writeAll(data);
    try w.flush();
}

fn clientThread(cn: *Conn, url_owned: []u8) void {
    defer engine.gpa.free(url_owned);
    defer {
        const io = engine.io;
        cn.write_mutex.lockUncancelable(io);
        cn.writer = null;
        if (cn.stream) |st| st.close(io);
        cn.stream = null;
        cn.write_mutex.unlock(io);
        cn.done.store(true, .release);
    }
    clientRun(cn, url_owned) catch |e| {
        deliverClose(cn, @errorName(e));
        return;
    };
    deliverClose(cn, "closed");
}

fn clientRun(cn: *Conn, url: []const u8) !void {
    const io = engine.io;
    const u = parseUrl(url) orelse return error.BadUrl;
    if (u.tls) return error.TlsNotSupportedUseWsOrAProxy;
    const addr = std.Io.net.IpAddress.resolve(io, u.host, u.port) catch try std.Io.net.IpAddress.parse(u.host, u.port);
    var stream = try addr.connect(io, .{ .mode = .stream });
    cn.stream = stream;
    cn.writer = stream.writer(io, &cn.write_buf);
    var read_buf: [256 * 1024]u8 = undefined;
    var sr = stream.reader(io, &read_buf);
    const r = &sr.interface;

    // handshake
    var key_raw: [16]u8 = undefined;
    cn.prng.random().bytes(&key_raw);
    var key: [24]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&key, &key_raw);
    {
        cn.write_mutex.lockUncancelable(io);
        defer cn.write_mutex.unlock(io);
        const w = &cn.writer.?.interface;
        try w.print("GET {s} HTTP/1.1\r\nHost: {s}:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {s}\r\nSec-WebSocket-Version: 13\r\nUser-Agent: moon2d\r\n\r\n", .{ u.path, u.host, u.port, key });
        try w.flush();
    }
    var expect: [28]u8 = undefined;
    {
        var sha1 = std.crypto.hash.Sha1.init(.{});
        sha1.update(&key);
        sha1.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        sha1.final(&digest);
        _ = std.base64.standard.Encoder.encode(&expect, &digest);
    }
    var head: std.ArrayList(u8) = .empty;
    defer head.deinit(engine.gpa);
    while (!std.mem.endsWith(u8, head.items, "\r\n\r\n")) {
        if (head.items.len > 8192) return error.BadHandshake;
        try head.append(engine.gpa, try r.takeByte());
    }
    if (!std.mem.startsWith(u8, head.items, "HTTP/1.1 101")) return error.HandshakeRefused;
    if (std.mem.indexOf(u8, head.items, &expect) == null) return error.BadHandshake;
    deliver(cn, .open, &.{}, false);

    // frames from the server (unmasked); fragmented messages are joined
    var msg: std.ArrayList(u8) = .empty;
    defer msg.deinit(engine.gpa);
    while (cn.open.load(.acquire)) {
        const h0 = try r.takeByte();
        const h1 = try r.takeByte();
        const fin = h0 & 0x80 != 0;
        const opcode = h0 & 0x0f;
        var len: u64 = h1 & 0x7f;
        if (len == 126) len = try r.takeInt(u16, .big) else if (len == 127) len = try r.takeInt(u64, .big);
        var mask: ?[4]u8 = null;
        if (h1 & 0x80 != 0) mask = (try r.takeArray(4)).*;
        if (len > 64 * 1024 * 1024) return error.MessageTooLarge;
        const start = msg.items.len;
        try msg.resize(engine.gpa, start + @as(usize, @intCast(len)));
        try r.readSliceAll(msg.items[start..]);
        if (mask) |m| for (msg.items[start..], 0..) |*b, i| {
            b.* ^= m[i % 4];
        };
        switch (opcode) {
            0x8 => return,
            0x9 => { // ping -> pong
                const payload = try engine.gpa.dupe(u8, msg.items[start..]);
                defer engine.gpa.free(payload);
                msg.shrinkRetainingCapacity(start);
                cn.write_mutex.lockUncancelable(io);
                defer cn.write_mutex.unlock(io);
                try writeFrame(cn, payload, 0xA, true);
                continue;
            },
            0xA => {
                msg.shrinkRetainingCapacity(start);
                continue;
            },
            else => {},
        }
        if (fin) {
            deliver(cn, .message, try engine.gpa.dupe(u8, msg.items), false);
            msg.clearRetainingCapacity();
        }
    }
}

// ---------------------------------------------------------------- WebSocket server

var listening = false;
var listener: std.Io.net.Server = undefined;
var listener_closing: std.atomic.Value(bool) = .init(false);
var accept_done: std.atomic.Value(bool) = .init(true);
var listen_port: u16 = 0;

fn acceptThread() void {
    const io = engine.io;
    defer accept_done.store(true, .release);
    while (!listener_closing.load(.acquire)) {
        const stream = listener.accept(io) catch |e| {
            if (listener_closing.load(.acquire)) return;
            log.warn("net: accept failed: {s}", .{@errorName(e)});
            io.sleep(.{ .nanoseconds = 10 * std.time.ns_per_ms }, .awake) catch {};
            continue;
        };
        if (listener_closing.load(.acquire)) {
            stream.close(io);
            return;
        }
        const t = spawnThread(.{}, peerThread, .{stream}) catch {
            stream.close(io);
            continue;
        };
        t.detach();
    }
}

fn peerThread(stream: std.Io.net.Stream) void {
    const io = engine.io;
    defer stream.close(io);
    var read_buf: [256 * 1024]u8 = undefined;
    var sr = stream.reader(io, &read_buf);
    var write_buf: [16 * 1024]u8 = undefined;
    var sw = stream.writer(io, &write_buf);
    var server = std.http.Server.init(&sr.interface, &sw.interface);
    var remote_buf: [64]u8 = undefined;
    const remote = std.fmt.bufPrint(&remote_buf, "{f}", .{stream.socket.address}) catch "";
    // plain HTTP requests (keep-alive) until the client upgrades to a WebSocket or leaves
    var req = while (true) {
        var r = server.receiveHead() catch return;
        switch (r.upgradeRequested()) {
            .websocket => |k| if (k != null) break r else return,
            else => if (!handleHttp(&r, remote)) return,
        }
    };
    const key = req.upgradeRequested().websocket.?;
    var ws = req.respondWebSocket(.{ .key = key }) catch return;
    ws.flush() catch return;
    const cn = newConn(.ws_peer, 0) catch return;
    cn.done.store(false, .release);
    cn.ws = ws;
    cn.stream = stream;
    defer {
        cn.write_mutex.lockUncancelable(io);
        cn.ws = null;
        cn.write_mutex.unlock(io);
        cn.done.store(true, .release);
    }
    deliver(cn, .open, &.{}, false);
    var reader = ws;
    while (cn.open.load(.acquire)) {
        const m = reader.readSmallMessage() catch |e| {
            deliverClose(cn, if (e == error.ConnectionClose) "closed" else @errorName(e));
            return;
        };
        switch (m.opcode) {
            .ping => {
                cn.write_mutex.lockUncancelable(io);
                if (cn.ws) |*w| w.writeMessage(m.data, .pong) catch {};
                cn.write_mutex.unlock(io);
            },
            .binary, .text => {
                if (m.data.len > max_message) {
                    deliverClose(cn, "message too large");
                    return;
                }
                deliver(cn, .message, engine.gpa.dupe(u8, m.data) catch continue, false);
            },
            else => {},
        }
    }
    deliverClose(cn, "closed");
}

/// Largest message a peer may send (bigger ones end the connection: server stability).
pub var max_message: usize = 1024 * 1024;

// ---------------------------------------------------------------- HTTP on the game port

/// Largest request body accepted (bigger ones get 413).
pub var max_body: usize = 8 * 1024 * 1024;
var http_to_lua = std.atomic.Value(bool).init(false);

const Pending = struct {
    done: std.atomic.Value(bool) = .init(false),
    status: u16 = 500,
    body: []u8 = &.{},
    /// "name\nvalue\n..."
    headers: []u8 = &.{},
};
var pending_mutex: std.Io.Mutex = .init;
var pending: std.AutoHashMapUnmanaged(u32, *Pending) = .empty;
var next_request: u32 = 1;

const StaticMount = struct { prefix: []u8, dir: []u8 };
var static_mutex: std.Io.Mutex = .init;
var statics: std.ArrayList(StaticMount) = .empty;

const Header = std.http.Header;

/// One request: static files natively, everything else through the main VM's Lua (moon.server)
/// when it serves HTTP. Returns whether the connection may stay open for another request.
fn handleHttp(req: *std.http.Server.Request, remote: []const u8) bool {
    const a = engine.gpa;
    const keep = req.head.keep_alive;
    // copy what we need before the body reader invalidates the head
    var blob: std.ArrayList(u8) = .empty;
    defer blob.deinit(a);
    const method = @tagName(req.head.method);
    blob.appendSlice(a, method) catch return false;
    blob.append(a, 0) catch return false;
    blob.appendSlice(a, req.head.target) catch return false;
    blob.append(a, 0) catch return false;
    blob.appendSlice(a, remote) catch return false;
    blob.append(a, 0) catch return false;
    var hit = req.iterateHeaders();
    while (hit.next()) |h| {
        for (h.name) |ch| blob.append(a, std.ascii.toLower(ch)) catch return false;
        blob.append(a, 1) catch return false;
        blob.appendSlice(a, h.value) catch return false;
        blob.append(a, 2) catch return false;
    }
    blob.append(a, 0) catch return false;

    if (req.head.method == .GET or req.head.method == .HEAD) {
        if (serveStatic(req, req.head.target)) |ok| return ok and keep;
    }
    if (!http_to_lua.load(.acquire)) {
        req.respond("moon2d server\n", .{ .status = .ok, .keep_alive = keep, .extra_headers = &.{.{ .name = "content-type", .value = "text/plain" }} }) catch return false;
        return keep;
    }
    // body
    var body_buf: [8192]u8 = undefined;
    const r = req.readerExpectContinue(&body_buf) catch return false;
    const body = r.allocRemaining(a, .limited(max_body)) catch |e| {
        if (e == error.StreamTooLong) req.respond("request body too large\n", .{ .status = .payload_too_large, .keep_alive = false }) catch {};
        return false;
    };
    defer a.free(body);
    blob.appendSlice(a, body) catch return false;

    // hand it to Lua and wait for the answer
    const io = engine.io;
    const pd = a.create(Pending) catch return false;
    pd.* = .{};
    pending_mutex.lockUncancelable(io);
    const id = next_request;
    next_request +%= 1;
    if (next_request == 0) next_request = 1;
    pending.put(a, id, pd) catch {
        pending_mutex.unlock(io);
        a.destroy(pd);
        return false;
    };
    pending_mutex.unlock(io);
    defer {
        pending_mutex.lockUncancelable(io);
        _ = pending.remove(id);
        pending_mutex.unlock(io);
        a.free(pd.body);
        a.free(pd.headers);
        a.destroy(pd);
    }
    push(0, .{ .kind = .http, .conn = id, .data = blob.toOwnedSlice(a) catch return false });
    const deadline = nowNs() + 30 * std.time.ns_per_s;
    while (!pd.done.load(.acquire)) {
        if (nowNs() > deadline) {
            req.respond("timed out\n", .{ .status = .gateway_timeout, .keep_alive = false }) catch {};
            return false;
        }
        io.sleep(.{ .nanoseconds = std.time.ns_per_ms }, .awake) catch {};
    }
    var headers: [32]Header = undefined;
    var nh: usize = 0;
    var it = std.mem.splitScalar(u8, pd.headers, '\n');
    while (nh < headers.len) {
        const name = it.next() orelse break;
        const val = it.next() orelse break;
        if (name.len == 0) break;
        headers[nh] = .{ .name = name, .value = val };
        nh += 1;
    }
    const status: std.http.Status = @enumFromInt(pd.status);
    req.respond(pd.body, .{ .status = status, .keep_alive = keep, .extra_headers = headers[0..nh] }) catch return false;
    return keep;
}

fn contentType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    const types = .{
        .{ ".html", "text/html; charset=utf-8" }, .{ ".js", "text/javascript" },        .{ ".mjs", "text/javascript" },
        .{ ".css", "text/css" },                  .{ ".json", "application/json" },     .{ ".wasm", "application/wasm" },
        .{ ".png", "image/png" },                 .{ ".jpg", "image/jpeg" },            .{ ".svg", "image/svg+xml" },
        .{ ".ico", "image/x-icon" },              .{ ".txt", "text/plain; charset=utf-8" }, .{ ".data", "application/octet-stream" },
        .{ ".ogg", "audio/ogg" },                 .{ ".mp3", "audio/mpeg" },            .{ ".wav", "audio/wav" },
        .{ ".zip", "application/zip" },           .{ ".exe", "application/octet-stream" },
    };
    inline for (types) |t| if (std.ascii.eqlIgnoreCase(ext, t[0])) return t[1];
    return "application/octet-stream";
}

/// Static mounts, longest prefix first: null when no mounted file exists (the request goes on to
/// the Lua routes), else whether the response went out.
fn serveStatic(req: *std.http.Server.Request, target: []const u8) ?bool {
    const io = engine.io;
    const a = engine.gpa;
    const path_part = target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
    var candidates: [8][]u8 = undefined;
    var n: usize = 0;
    defer for (candidates[0..n]) |f| a.free(f);
    {
        static_mutex.lockUncancelable(io);
        defer static_mutex.unlock(io);
        for (statics.items) |m| {
            if (n == candidates.len) break;
            if (!std.mem.startsWith(u8, path_part, m.prefix)) continue;
            var rel = path_part[m.prefix.len..];
            // no way out of the directory
            if (std.mem.indexOf(u8, rel, "..") != null or std.mem.indexOfScalar(u8, rel, '\\') != null or std.mem.indexOfScalar(u8, rel, 0) != null or std.mem.indexOfScalar(u8, rel, ':') != null) {
                req.respond("bad path\n", .{ .status = .bad_request }) catch return false;
                return true;
            }
            while (rel.len > 0 and rel[0] == '/') rel = rel[1..];
            const want_index = rel.len == 0 or rel[rel.len - 1] == '/';
            candidates[n] = (if (want_index)
                std.fmt.allocPrint(a, "{s}/{s}index.html", .{ m.dir, rel })
            else
                std.fmt.allocPrint(a, "{s}/{s}", .{ m.dir, rel })) catch return false;
            n += 1;
        }
    }
    for (candidates[0..n]) |fp| {
        const data = std.Io.Dir.cwd().readFileAlloc(io, fp, a, .limited(256 * 1024 * 1024)) catch continue;
        defer a.free(data);
        req.respond(data, .{ .extra_headers = &.{
            .{ .name = "content-type", .value = contentType(fp) },
            .{ .name = "cache-control", .value = "no-cache" },
        } }) catch return false;
        return true;
    }
    return null;
}

fn httpServe(on: bool) void {
    http_to_lua.store(on, .release);
}

fn staticMount(prefix: []const u8, dir: []const u8) !void {
    const io = engine.io;
    const a = engine.gpa;
    static_mutex.lockUncancelable(io);
    defer static_mutex.unlock(io);
    const p = if (std.mem.endsWith(u8, prefix, "/")) try a.dupe(u8, prefix) else try std.fmt.allocPrint(a, "{s}/", .{prefix});
    errdefer a.free(p);
    const d = try a.dupe(u8, std.mem.trimEnd(u8, dir, "/\\"));
    try statics.append(a, .{ .prefix = p, .dir = d });
    // longest prefix first, so "/play/" wins over "/"
    std.mem.sort(StaticMount, statics.items, {}, struct {
        fn lt(_: void, x: StaticMount, y: StaticMount) bool {
            return x.prefix.len > y.prefix.len;
        }
    }.lt);
    log.info("net: serving {s} from {s}", .{ p, d });
}

fn respond(l: *c.State, id: i64, status: i64, body: ?[]const u8, headers: ?bind.Table) !bool {
    const io = engine.io;
    const a = engine.gpa;
    pending_mutex.lockUncancelable(io);
    const pd = pending.get(@intCast(id));
    pending_mutex.unlock(io);
    const p = pd orelse return false;
    if (p.done.load(.acquire)) return false;
    var hb: std.ArrayList(u8) = .empty;
    errdefer hb.deinit(a);
    if (headers) |h| {
        c.lua_pushnil(l);
        while (c.lua_next(l, h.idx) != 0) {
            defer c.lua_pop(l, 1);
            const k = bind.toStr(l, -2) orelse continue;
            const v = bind.toStr(l, -1) orelse continue;
            if (std.mem.indexOfAny(u8, k, "\r\n:") != null or std.mem.indexOfAny(u8, v, "\r\n") != null) continue;
            try hb.appendSlice(a, k);
            try hb.append(a, '\n');
            try hb.appendSlice(a, v);
            try hb.append(a, '\n');
        }
    }
    p.headers = try hb.toOwnedSlice(a);
    p.body = try a.dupe(u8, body orelse "");
    p.status = @intCast(std.math.clamp(status, 100, 599));
    p.done.store(true, .release);
    return true;
}

// ---------------------------------------------------------------- web (browser WebSocket)

extern fn moon_net_open(id: u32, url: [*:0]const u8) void;
extern fn moon_net_send(id: u32, data: [*]const u8, len: u32) void;
extern fn moon_net_close(id: u32) void;

export fn moon_net_event(id: u32, kind: c_int, data: ?[*]const u8, len: u32) void {
    if (!engine.is_web) return;
    const cn = getConn(id) orelse return;
    switch (kind) {
        0 => deliver(cn, .open, &.{}, false),
        1 => if (data) |d| deliver(cn, .message, engine.gpa.dupe(u8, d[0..len]) catch return, false),
        else => deliverClose(cn, if (data) |d| d[0..len] else "closed"),
    }
}

// ---------------------------------------------------------------- Lua API

fn readSim(l: *c.State, t: c_int, base: Sim) Sim {
    return .{
        .latency_ms = bind.fieldNum(l, t, "latency", base.latency_ms),
        .jitter_ms = bind.fieldNum(l, t, "jitter", base.jitter_ms),
        .loss = bind.fieldNum(l, t, "loss", base.loss),
    };
}

fn connect(l: *c.State, url: []const u8, opts: ?bind.Table) !i64 {
    const u = parseUrl(url) orelse return bind.fail("net.connect: url must be ws://host:port/path (got '{s}')", .{url});
    _ = u;
    const cn = try newConn(if (engine.is_web) .web else .ws_client, my_inbox);
    if (opts) |o| cn.sim = readSim(l, o.idx, cn.sim);
    if (engine.is_web) {
        const z = try engine.gpa.dupeSentinel(u8, url, 0);
        defer engine.gpa.free(z);
        moon_net_open(cn.id, z.ptr);
    } else {
        const owned = try engine.gpa.dupe(u8, url);
        cn.done.store(false, .release);
        cn.thread = spawnThread(.{}, clientThread, .{ cn, owned }) catch |e| {
            engine.gpa.free(owned);
            cn.done.store(true, .release);
            cn.open.store(false, .release);
            return bind.fail("net.connect: {s}", .{@errorName(e)});
        };
        cn.thread.?.detach();
    }
    return cn.id;
}

fn listen(l: *c.State, port: i64, opts: ?bind.Table) !bind.Pushed {
    if (engine.is_web) return bind.fail("net.listen: servers do not run in the browser", .{});
    if (listening) return bind.fail("net.listen: already listening", .{});
    var host: []const u8 = "0.0.0.0";
    if (opts) |o| {
        if (c.lua_getfield(l, o.idx, "host") == c.TSTRING) host = bind.toStr(l, -1).?;
        c.lua_pop(l, 1);
    }
    const addr = std.Io.net.IpAddress.parse(host, @intCast(port)) catch return bind.fail("net.listen: bad host '{s}'", .{host});
    listener = addr.listen(engine.io, .{ .reuse_address = true }) catch |e| {
        c.lua_pushboolean(l, 0);
        bind.pushStr(l, @errorName(e));
        return .{ .n = 2 };
    };
    listener_closing.store(false, .release);
    accept_done.store(false, .release);
    listen_port = @intCast(port);
    const t = spawnThread(.{}, acceptThread, .{}) catch |e| {
        accept_done.store(true, .release);
        listener.deinit(engine.io);
        return bind.fail("net.listen: {s}", .{@errorName(e)});
    };
    t.detach();
    listening = true;
    log.info("net: listening on {s}:{d} (WebSocket path /ws)", .{ host, port });
    c.lua_pushboolean(l, 1);
    return .{ .n = 1 };
}

fn loopback() !struct { i64, i64 } {
    const a = try newConn(.loopback, my_inbox);
    const b = try newConn(.loopback, my_inbox);
    a.peer = b.id;
    b.peer = a.id;
    deliver(a, .open, &.{}, false);
    deliver(b, .open, &.{}, false);
    return .{ a.id, b.id };
}

fn send(l: *c.State, id: i64, value: bind.Any, opts: ?bind.Table) !bool {
    const cn = getConn(@intCast(id)) orelse return false;
    if (!cn.open.load(.acquire)) return false;
    const unreliable = if (opts) |o| bind.fieldBool(l, o.idx, "unreliable", false) else false;
    const bytes = try pack.encodeToBuffer(l, value.idx, true);
    _ = cn.msgs_out.fetchAdd(1, .monotonic);
    _ = cn.bytes_out.fetchAdd(bytes.len, .monotonic);
    const io = engine.io;
    switch (cn.kind) {
        .loopback => {
            const peer = getConn(cn.peer) orelse return false;
            if (!peer.open.load(.acquire)) return false;
            deliver(peer, .message, try engine.gpa.dupe(u8, bytes), unreliable);
        },
        .ws_client => {
            cn.write_mutex.lockUncancelable(io);
            defer cn.write_mutex.unlock(io);
            writeFrame(cn, bytes, 0x2, true) catch return false;
        },
        .ws_peer => {
            cn.write_mutex.lockUncancelable(io);
            defer cn.write_mutex.unlock(io);
            const w = &(cn.ws orelse return false);
            w.writeMessage(bytes, .binary) catch return false;
        },
        .web => if (engine.is_web) moon_net_send(cn.id, bytes.ptr, @intCast(bytes.len)),
    }
    return true;
}

fn close(id: i64) void {
    const cn = getConn(@intCast(id)) orelse return;
    cn.finished = true;
    if (!cn.open.load(.acquire)) return;
    const io = engine.io;
    switch (cn.kind) {
        .loopback => {
            cn.open.store(false, .release);
            if (getConn(cn.peer)) |peer| deliverClose(peer, "closed");
        },
        .ws_client => {
            cn.write_mutex.lockUncancelable(io);
            writeFrame(cn, &.{}, 0x8, true) catch {};
            cn.write_mutex.unlock(io);
            cn.open.store(false, .release);
            if (cn.stream) |s| s.shutdown(io, .both) catch {};
        },
        .ws_peer => {
            cn.write_mutex.lockUncancelable(io);
            if (cn.ws) |*w| w.writeMessage(&.{}, .connection_close) catch {};
            cn.write_mutex.unlock(io);
            cn.open.store(false, .release);
        },
        .web => {
            cn.open.store(false, .release);
            if (engine.is_web) moon_net_close(cn.id);
        },
    }
}

fn poll(l: *c.State) !bind.Pushed {
    const b = inbox(my_inbox) orelse return bind.fail("net: out of memory", .{});
    const io = engine.io;
    const t_now = nowNs();
    var ready: std.ArrayList(Event) = .empty;
    defer ready.deinit(engine.gpa);
    {
        b.mutex.lockUncancelable(io);
        defer b.mutex.unlock(io);
        var j: usize = 0;
        for (b.events.items) |ev| {
            if (ev.at <= t_now) {
                try ready.append(engine.gpa, ev);
            } else {
                b.events.items[j] = ev;
                j += 1;
            }
        }
        b.events.shrinkRetainingCapacity(j);
    }
    c.lua_createtable(l, @intCast(ready.items.len), 0);
    const list = c.lua_gettop(l);
    var n: c.Integer = 0;
    for (ready.items) |ev| {
        defer engine.gpa.free(ev.data);
        c.lua_createtable(l, 0, 4);
        bind.setStr(l, -1, "type", @tagName(ev.kind));
        if (ev.kind == .room) {
            bind.setInt(l, -1, "from", ev.conn);
        } else bind.setInt(l, -1, "conn", ev.conn);
        if ((ev.kind == .message or ev.kind == .room) and ev.data.len > 0) {
            pack.decodeBytes(l, ev.data) catch {
                c.lua_pop(l, 1);
                continue;
            };
            c.lua_setfield(l, -2, "data");
        } else if (ev.kind == .close) {
            bind.setStr(l, -1, "reason", ev.data);
            if (getConn(ev.conn)) |cn| cn.finished = true;
        } else if (ev.kind == .http) {
            pushRequest(l, ev.data);
            c.lua_setfield(l, -2, "data");
        }
        n += 1;
        c.lua_rawseti(l, list, n);
    }
    reap();
    return .{ .n = 1 };
}

/// method\0target\0remote\0(name\1value\2)*\0body -> { method, path, query, remote, headers, body }
fn pushRequest(l: *c.State, data: []const u8) void {
    var rest = data;
    const method = cut(&rest, 0);
    const target = cut(&rest, 0);
    const remote = cut(&rest, 0);
    const hdrs = cut(&rest, 0);
    c.lua_createtable(l, 0, 6);
    bind.setStr(l, -1, "method", method);
    const q = std.mem.indexOfScalar(u8, target, '?');
    bind.setStr(l, -1, "path", if (q) |i| target[0..i] else target);
    bind.setStr(l, -1, "query", if (q) |i| target[i + 1 ..] else "");
    bind.setStr(l, -1, "remote", remote);
    c.lua_createtable(l, 0, 8);
    var hs = hdrs;
    while (hs.len > 0) {
        const name = cut(&hs, 1);
        const value = cut(&hs, 2);
        bind.pushStr(l, name);
        bind.pushStr(l, value);
        c.lua_rawset(l, -3);
    }
    c.lua_setfield(l, -2, "headers");
    bind.setStr(l, -1, "body", rest);
}

fn cut(rest: *[]const u8, sep: u8) []const u8 {
    const i = std.mem.indexOfScalar(u8, rest.*, sep) orelse {
        const all = rest.*;
        rest.* = rest.*[rest.len..];
        return all;
    };
    const head = rest.*[0..i];
    rest.* = rest.*[i + 1 ..];
    return head;
}

/// Free this VM's connections that are closed on both ends of the program (the owner knows, and
/// no I/O thread holds them). Only the owner sends on a connection, so nobody else can be using it.
fn reap() void {
    const io = engine.io;
    registry_mutex.lockUncancelable(io);
    defer registry_mutex.unlock(io);
    var dead: [32]u32 = undefined;
    var nd: usize = 0;
    var it = conns.iterator();
    while (it.next()) |kv| {
        const cn = kv.value_ptr.*;
        if (nd < dead.len and cn.finished and cn.done.load(.acquire) and !cn.open.load(.acquire) and cn.owner.load(.acquire) == my_inbox) {
            dead[nd] = cn.id;
            nd += 1;
        }
    }
    for (dead[0..nd]) |id| {
        if (conns.fetchRemove(id)) |kv| engine.gpa.destroy(kv.value);
    }
}

/// Free everything at exit. Live sockets are shut down first so their I/O threads end and clean
/// up; a thread that does not finish within a moment is left to the OS.
pub fn shutdown() void {
    const io = engine.io;
    if (listening) {
        // wake the blocked accept with a connection of our own, then close the socket
        listener_closing.store(true, .release);
        if (std.Io.net.IpAddress.parse("127.0.0.1", listen_port)) |addr| {
            if (addr.connect(io, .{ .mode = .stream })) |st| st.close(io) else |_| {}
        } else |_| {}
        var w: u32 = 0;
        while (!accept_done.load(.acquire) and w < 100) : (w += 1) io.sleep(.{ .nanoseconds = 10 * std.time.ns_per_ms }, .awake) catch {};
        if (accept_done.load(.acquire)) listener.deinit(io);
        listening = false;
    }
    {
        registry_mutex.lockUncancelable(io);
        var it = rooms.iterator();
        while (it.next()) |kv| kv.value_ptr.*.stop.store(true, .release);
        registry_mutex.unlock(io);
        var w: u32 = 0;
        while (w < 200) : (w += 1) {
            var busy = false;
            registry_mutex.lockUncancelable(io);
            var rit = rooms.iterator();
            while (rit.next()) |kv| {
                if (!kv.value_ptr.*.done.load(.acquire)) busy = true;
            }
            registry_mutex.unlock(io);
            if (!busy) break;
            io.sleep(.{ .nanoseconds = 10 * std.time.ns_per_ms }, .awake) catch {};
        }
    }
    {
        registry_mutex.lockUncancelable(io);
        var it = conns.iterator();
        while (it.next()) |kv| {
            const cn = kv.value_ptr.*;
            if (cn.done.load(.acquire)) continue;
            cn.open.store(false, .release);
            cn.write_mutex.lockUncancelable(io);
            if (cn.stream) |st| st.shutdown(io, .both) catch {};
            cn.write_mutex.unlock(io);
        }
        registry_mutex.unlock(io);
    }
    var waited: u32 = 0;
    while (waited < 50) : (waited += 1) {
        var busy = false;
        registry_mutex.lockUncancelable(io);
        var it = conns.iterator();
        while (it.next()) |kv| {
            if (!kv.value_ptr.*.done.load(.acquire)) busy = true;
        }
        registry_mutex.unlock(io);
        if (!busy) break;
        io.sleep(.{ .nanoseconds = 10 * std.time.ns_per_ms }, .awake) catch {};
    }
    registry_mutex.lockUncancelable(io);
    defer registry_mutex.unlock(io);
    var it = conns.iterator();
    var keep: std.AutoHashMapUnmanaged(u32, *Conn) = .empty;
    while (it.next()) |kv| {
        if (kv.value_ptr.*.done.load(.acquire)) {
            engine.gpa.destroy(kv.value_ptr.*);
        } else keep.put(engine.gpa, kv.key_ptr.*, kv.value_ptr.*) catch {};
    }
    conns.deinit(engine.gpa);
    conns = keep;
    var ib = inboxes.iterator();
    while (ib.next()) |kv| {
        for (kv.value_ptr.*.events.items) |ev| engine.gpa.free(ev.data);
        kv.value_ptr.*.events.deinit(engine.gpa);
        engine.gpa.destroy(kv.value_ptr.*);
    }
    inboxes.deinit(engine.gpa);
    inboxes = .empty;
    var rm = rooms.iterator();
    while (rm.next()) |kv| {
        if (kv.value_ptr.*.done.load(.acquire)) {
            engine.gpa.free(kv.value_ptr.*.kind);
            engine.gpa.free(kv.value_ptr.*.args);
            engine.gpa.destroy(kv.value_ptr.*);
        }
    }
    rooms.deinit(engine.gpa);
    rooms = .empty;
    default_sim = .{};
    for (statics.items) |m| {
        engine.gpa.free(m.prefix);
        engine.gpa.free(m.dir);
    }
    statics.deinit(engine.gpa);
    statics = .empty;
    pending_mutex.lockUncancelable(io);
    pending.deinit(engine.gpa);
    pending = .empty;
    pending_mutex.unlock(io);
    http_to_lua.store(false, .release);
}

fn sim(l: *c.State, id: bind.Index, opts: bind.Table) void {
    if (c.lua_isnoneornil(l, id.idx)) {
        default_sim = readSim(l, opts.idx, default_sim);
        return;
    }
    const cn = getConn(@intCast(c.lua_tointegerx(l, id.idx, null))) orelse return;
    cn.sim = readSim(l, opts.idx, cn.sim);
}

fn stats(l: *c.State, id: i64) bind.Pushed {
    const cn = getConn(@intCast(id)) orelse {
        c.lua_pushnil(l);
        return .{ .n = 1 };
    };
    c.lua_createtable(l, 0, 5);
    bind.setInt(l, -1, "bytes_in", @intCast(cn.bytes_in.load(.monotonic)));
    bind.setInt(l, -1, "bytes_out", @intCast(cn.bytes_out.load(.monotonic)));
    bind.setInt(l, -1, "msgs_in", @intCast(cn.msgs_in.load(.monotonic)));
    bind.setInt(l, -1, "msgs_out", @intCast(cn.msgs_out.load(.monotonic)));
    bind.setBool(l, -1, "open", cn.open.load(.acquire));
    return .{ .n = 1 };
}

fn assign(id: i64, room: i64) bool {
    const cn = getConn(@intCast(id)) orelse return false;
    cn.owner.store(@intCast(room), .release);
    return true;
}

fn now() f64 {
    return @as(f64, @floatFromInt(nowNs())) / std.time.ns_per_s;
}

// ---------------------------------------------------------------- rooms (server)

const Room = struct {
    id: u32,
    kind: []u8,
    args: []u8,
    stop: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
};

var rooms: std.AutoHashMapUnmanaged(u32, *Room) = .empty;
var next_room: u32 = 1;

/// Set by app.zig: runs a room VM until it stops (implemented there, it owns the main loop).
pub var room_runner: ?*const fn (room_id: u32, kind: []const u8, args: []const u8, stop: *std.atomic.Value(bool)) void = null;

fn roomThread(r: *Room) void {
    if (room_runner) |run| run(r.id, r.kind, r.args, &r.stop);
    push(0, .{ .kind = .room, .conn = r.id, .data = engine.gpa.dupe(u8, &[_]u8{ 0x81, 0xa1, 't', 0xa6, 'c', 'l', 'o', 's', 'e', 'd' }) catch &.{} });
    r.done.store(true, .release);
}

fn roomStart(l: *c.State, kind: []const u8, args: bind.Index) !i64 {
    if (engine.is_web) return bind.fail("net.room_start: rooms run on servers", .{});
    const io = engine.io;
    const bytes = if (c.lua_isnoneornil(l, args.idx)) &[_]u8{0xc0} else try pack.encodeToBuffer(l, args.idx, true);
    const r = try engine.gpa.create(Room);
    registry_mutex.lockUncancelable(io);
    r.* = .{ .id = next_room, .kind = try engine.gpa.dupe(u8, kind), .args = try engine.gpa.dupe(u8, bytes) };
    next_room += 1;
    rooms.put(engine.gpa, r.id, r) catch {};
    registry_mutex.unlock(io);
    _ = inbox(r.id);
    r.thread = spawnThread(.{ .stack_size = 16 * 1024 * 1024 }, roomThread, .{r}) catch |e| return bind.fail("net.room_start: {s}", .{@errorName(e)});
    r.thread.?.detach();
    return r.id;
}

fn roomSend(l: *c.State, room: i64, value: bind.Any) !bool {
    const bytes = try pack.encodeToBuffer(l, value.idx, true);
    push(@intCast(room), .{ .kind = .room, .conn = my_inbox, .data = try engine.gpa.dupe(u8, bytes) });
    return true;
}

fn lobbySend(l: *c.State, value: bind.Any) !bool {
    const bytes = try pack.encodeToBuffer(l, value.idx, true);
    push(0, .{ .kind = .room, .conn = my_inbox, .data = try engine.gpa.dupe(u8, bytes) });
    return true;
}

fn roomStop(room: i64) void {
    const io = engine.io;
    registry_mutex.lockUncancelable(io);
    defer registry_mutex.unlock(io);
    if (rooms.get(@intCast(room))) |r| r.stop.store(true, .release);
}

fn roomId() i64 {
    return my_inbox;
}

/// --net-sim: the default simulation for every new connection.
pub fn setDefaultSim(v: [3]f64) void {
    default_sim = .{ .latency_ms = v[0], .jitter_ms = v[1], .loss = v[2] / 100.0 };
    log.info("net: simulating {d} ms latency, {d} ms jitter, {d}% loss", .{ v[0], v[1], v[2] });
}

/// Room threads call this first: their VM reads its own inbox.
pub fn setRoomInbox(id: u32) void {
    my_inbox = id;
}

test "url parsing" {
    const u = parseUrl("ws://example.com:7777/ws").?;
    try std.testing.expectEqualStrings("example.com", u.host);
    try std.testing.expectEqual(@as(u16, 7777), u.port);
    try std.testing.expectEqualStrings("/ws", u.path);
    try std.testing.expect(parseUrl("http://x") == null);
    try std.testing.expectEqual(@as(u16, 443), parseUrl("wss://h/").?.port);
}
