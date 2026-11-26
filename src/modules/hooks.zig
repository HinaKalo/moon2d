//! Per-frame and lifecycle hooks of native modules, called by app.zig in a fixed order.
const std = @import("std");

const lifecycle = .{
    @import("audio.zig"),
    @import("fx.zig"),
};

/// After the window (and GL context) exists.
pub fn afterWindow() void {
    inline for (lifecycle) |m| if (@hasDecl(m, "afterWindow")) m.afterWindow();
}

/// After a frame was presented.
pub fn afterFrame(dt: f64) void {
    inline for (lifecycle) |m| if (@hasDecl(m, "afterFrame")) m.afterFrame(dt);
}

/// A non-Lua file changed on disk.
pub fn onFileChanged(path: []const u8) void {
    inline for (lifecycle) |m| if (@hasDecl(m, "onFileChanged")) m.onFileChanged(path);
}

/// The Lua VM was destroyed for a reload.
pub fn onLuaReload() void {
    inline for (lifecycle) |m| if (@hasDecl(m, "onLuaReload")) m.onLuaReload();
}

pub fn shutdown() void {
    inline for (lifecycle) |m| if (@hasDecl(m, "shutdown")) m.shutdown();
}
