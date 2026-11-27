//! moon.crypto — the few cryptographic pieces game servers need: password hashing (argon2id),
//! unguessable tokens, and SHA-256 digests (file manifests, integrity checks).
//!
//!   local h = moon.crypto.hash_password("hunter2")        -- store h, never the password
//!   moon.crypto.verify_password(h, "hunter2")             -- true
//!   local token = moon.crypto.token()                      -- 64 hex chars from the OS's CSPRNG
//!   moon.crypto.sha256("text")                             -- hex digest
//!
//! Not for gameplay randomness (use moon.rng: it is seeded and replayable).
const std = @import("std");
const engine = @import("../core/engine.zig");
const bind = @import("../lua/bind.zig");
const c = @import("../lua/c.zig");

pub const lua_name = "crypto";

pub const lua_api = .{
    .hash_password = hashPassword,
    .verify_password = verifyPassword,
    .token = token,
    .sha256 = sha256,
    .sha256_file = sha256File,
    .hmac_sha256 = hmacSha256,
    .equal = constantTimeEqual,
};

pub const lua_docs = .{
    .hash_password = .{ "password: string", "string", "argon2id hash in PHC format (salted; about 20 MB and a few ms per call: fine for logins, not per frame)." },
    .verify_password = .{ "hash: string, password: string", "boolean", "Whether the password matches a hash from hash_password." },
    .token = .{ "bytes?: integer", "string", "Random hex string from the OS's secure generator (default 32 bytes = 64 hex chars)." },
    .sha256 = .{ "data: string", "string", "SHA-256 of a string, hex." },
    .sha256_file = .{ "path: string", "string?", "SHA-256 of a file on disk (absolute, or relative to the working directory), hex; nil if unreadable." },
    .hmac_sha256 = .{ "key: string, data: string", "string", "HMAC-SHA-256, hex (signing tokens and payloads)." },
    .equal = .{ "a: string, b: string", "boolean", "Constant-time string comparison (compare secrets and signatures with this)." },
};

const params: std.crypto.pwhash.argon2.Params = .owasp_2id;

fn hashPassword(l: *c.State, password: []const u8) !bind.Pushed {
    var buf: [128]u8 = undefined;
    const h = std.crypto.pwhash.argon2.strHash(password, .{ .allocator = engine.gpa, .params = params, .mode = .argon2id }, &buf, engine.io) catch |e| {
        return bind.fail("crypto.hash_password: {s}", .{@errorName(e)});
    };
    bind.pushStr(l, h);
    return .{ .n = 1 };
}

fn verifyPassword(hash: []const u8, password: []const u8) bool {
    std.crypto.pwhash.argon2.strVerify(hash, password, .{ .allocator = engine.gpa }, engine.io) catch return false;
    return true;
}

fn token(l: *c.State, bytes: ?i64) !bind.Pushed {
    const n: usize = @intCast(std.math.clamp(bytes orelse 32, 1, 256));
    var raw: [256]u8 = undefined;
    engine.io.randomSecure(raw[0..n]) catch engine.io.random(raw[0..n]);
    var hex: [512]u8 = undefined;
    const out = std.fmt.bufPrint(&hex, "{x}", .{raw[0..n]}) catch unreachable;
    bind.pushStr(l, out);
    return .{ .n = 1 };
}

fn pushHex(l: *c.State, digest: []const u8) void {
    var hex: [128]u8 = undefined;
    bind.pushStr(l, std.fmt.bufPrint(&hex, "{x}", .{digest}) catch unreachable);
}

fn sha256(l: *c.State, data: []const u8) bind.Pushed {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &d, .{});
    pushHex(l, &d);
    return .{ .n = 1 };
}

/// SHA-256 of a file, streamed (shared with the updater).
pub fn fileDigest(path: []const u8) ?[32]u8 {
    const io = engine.io;
    var f = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer f.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var r = f.reader(io, &buf);
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    while (true) {
        const chunk = r.interface.peekGreedy(1) catch |e| switch (e) {
            error.EndOfStream => break,
            else => return null,
        };
        h.update(chunk);
        r.interface.toss(chunk.len);
    }
    var d: [32]u8 = undefined;
    h.final(&d);
    return d;
}

fn sha256File(l: *c.State, path: []const u8) bind.Pushed {
    const d = fileDigest(path) orelse {
        c.lua_pushnil(l);
        return .{ .n = 1 };
    };
    pushHex(l, &d);
    return .{ .n = 1 };
}

fn hmacSha256(l: *c.State, key: []const u8, data: []const u8) bind.Pushed {
    var d: [32]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&d, data, key);
    pushHex(l, &d);
    return .{ .n = 1 };
}

fn constantTimeEqual(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var diff: u8 = 0;
    for (a, b) |x, y| diff |= x ^ y;
    return diff == 0;
}

test "sha256 hex" {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("abc", &d, .{});
    var hex: [64]u8 = undefined;
    _ = try std.fmt.bufPrint(&hex, "{x}", .{&d});
    try std.testing.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", &hex);
}
