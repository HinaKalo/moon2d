//! moon2d admin <server-url> <command> [args] [--token T]: the admin routes of a running
//! `moon2d serve` (moon.backend), from the command line. The token comes from --token, or the
//! MOON_ADMIN_TOKEN environment variable (the server writes it to admin_token.txt in its save
//! directory on first start, or takes conf server.admin_token).
//!
//!   stats                         counts of users, saves, scores, events, crashes, rooms
//!   users [search]                the latest 100 users (matching name or display name)
//!   ban <user-id> | unban <user-id>
//!   config <key> <json> [rollout] set a remote config value (rollout: percent of users)
//!   config <key> --delete         remove it
//!   crashes [n]                   latest crash reports
//!   events [name]                 event counts, or the latest events of one name
//!   rooms                         running rooms
//!   delete-score <board> <user-id>
const std = @import("std");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");

const usage =
    \\usage: moon2d admin <server-url> <command> [args] [--token T]
    \\  stats | users [q] | ban <id> | unban <id> | config <key> <json> [rollout] | config <key> --delete
    \\  crashes [n] | events [name] | rooms | delete-score <board> <user-id>
;

pub fn run(args: []const []const u8) u8 {
    const a = engine.gpa;
    var positional: std.ArrayList([]const u8) = .empty;
    defer positional.deinit(a);
    var token: ?[]const u8 = engine.getEnv("MOON_ADMIN_TOKEN");
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--token") and i + 1 < args.len) {
            token = args[i + 1];
            i += 1;
        } else positional.append(a, args[i]) catch return 1;
    }
    const p = positional.items;
    if (p.len < 2) {
        log.err("{s}", .{usage});
        return 1;
    }
    const tok = token orelse {
        log.err("admin: no token (--token, or MOON_ADMIN_TOKEN; the server keeps it in admin_token.txt in its save directory)", .{});
        return 1;
    };
    const base = std.mem.trimEnd(u8, p[0], "/");
    const cmd = p[1];
    const rest = p[2..];
    var path: []u8 = &.{};
    defer a.free(path);
    var method: std.http.Method = .GET;
    var body: ?[]u8 = null;
    defer if (body) |b| a.free(b);
    if (std.mem.eql(u8, cmd, "stats") or std.mem.eql(u8, cmd, "rooms")) {
        path = std.fmt.allocPrint(a, "/api/admin/{s}", .{cmd}) catch return 1;
    } else if (std.mem.eql(u8, cmd, "users")) {
        path = std.fmt.allocPrint(a, "/api/admin/users?q={s}", .{if (rest.len > 0) rest[0] else ""}) catch return 1;
    } else if (std.mem.eql(u8, cmd, "crashes")) {
        path = std.fmt.allocPrint(a, "/api/admin/crashes?limit={s}", .{if (rest.len > 0) rest[0] else "20"}) catch return 1;
    } else if (std.mem.eql(u8, cmd, "events")) {
        path = if (rest.len > 0) std.fmt.allocPrint(a, "/api/admin/events?name={s}", .{rest[0]}) catch return 1 else a.dupe(u8, "/api/admin/events") catch return 1;
    } else if (std.mem.eql(u8, cmd, "ban") or std.mem.eql(u8, cmd, "unban")) {
        if (rest.len < 1) return usageErr();
        _ = std.fmt.parseInt(i64, rest[0], 10) catch return usageErr();
        method = .POST;
        path = a.dupe(u8, "/api/admin/ban") catch return 1;
        body = std.fmt.allocPrint(a, "{{\"user\":{s},\"unban\":{s}}}", .{ rest[0], if (std.mem.eql(u8, cmd, "unban")) "true" else "false" }) catch return 1;
    } else if (std.mem.eql(u8, cmd, "config")) {
        if (rest.len < 2) return usageErr();
        method = .POST;
        path = a.dupe(u8, "/api/admin/config") catch return 1;
        var key: std.Io.Writer.Allocating = .init(a);
        defer key.deinit();
        std.json.Stringify.value(rest[0], .{}, &key.writer) catch return 1;
        if (std.mem.eql(u8, rest[1], "--delete")) {
            body = std.fmt.allocPrint(a, "{{\"key\":{s}}}", .{key.written()}) catch return 1;
        } else {
            // the value must be JSON already (42, true, "text", {"a":1})
            const parsed = std.json.parseFromSlice(std.json.Value, a, rest[1], .{}) catch {
                log.err("admin: value '{s}' is not JSON (quote strings: '\"text\"')", .{rest[1]});
                return 1;
            };
            parsed.deinit();
            const rollout = if (rest.len > 2) rest[2] else "100";
            _ = std.fmt.parseInt(i64, rollout, 10) catch return usageErr();
            body = std.fmt.allocPrint(a, "{{\"key\":{s},\"value\":{s},\"rollout\":{s}}}", .{ key.written(), rest[1], rollout }) catch return 1;
        }
    } else if (std.mem.eql(u8, cmd, "delete-score")) {
        if (rest.len < 2) return usageErr();
        method = .DELETE;
        path = std.fmt.allocPrint(a, "/api/admin/scores/{s}/{s}", .{ rest[0], rest[1] }) catch return 1;
    } else return usageErr();

    const url = std.fmt.allocPrint(a, "{s}{s}", .{ base, path }) catch return 1;
    defer a.free(url);
    const auth = std.fmt.allocPrint(a, "Bearer {s}", .{tok}) catch return 1;
    defer a.free(auth);
    var client: std.http.Client = .{ .allocator = a, .io = engine.io };
    defer client.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const res = client.fetch(.{
        .location = .{ .url = url },
        .method = method,
        .payload = body,
        .headers = .{
            .user_agent = .{ .override = "moon2d-admin" },
            .authorization = .{ .override = auth },
            .content_type = .{ .override = "application/json" },
        },
        .response_writer = &out.writer,
    }) catch |e| {
        log.err("admin: {s}: {s}", .{ url, @errorName(e) });
        return 1;
    };
    var stdout_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(engine.io, &stdout_buf);
    stdout.interface.print("{s}\n", .{out.written()}) catch {};
    stdout.interface.flush() catch {};
    const code = @intFromEnum(res.status);
    if (code < 200 or code >= 300) {
        log.err("admin: HTTP {d}", .{code});
        return 1;
    }
    return 0;
}

fn usageErr() u8 {
    log.err("{s}", .{usage});
    return 1;
}
