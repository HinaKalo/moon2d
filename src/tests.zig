//! Zig unit tests (zig build test). Lua runtime tests run separately via `moon2d --test tests/lua`.
const std = @import("std");
const engine = @import("core/engine.zig");

test {
    engine.init(std.testing.allocator, std.testing.io);
    std.testing.refAllDecls(@import("core/vfs.zig"));
    std.testing.refAllDecls(@import("core/detmath.zig"));
    std.testing.refAllDecls(@import("core/zflate.zig"));
    std.testing.refAllDecls(@import("core/aseprite.zig"));
    std.testing.refAllDecls(@import("lua/bind_test.zig"));
    std.testing.refAllDecls(@import("lua/vm_threads_test.zig"));
    std.testing.refAllDecls(@import("modules/index.zig"));
    std.testing.refAllDecls(@import("modules/font.zig"));
    std.testing.refAllDecls(@import("modules/input.zig"));
    std.testing.refAllDecls(@import("modules/audio.zig"));
    std.testing.refAllDecls(@import("modules/rng.zig"));
    std.testing.refAllDecls(@import("modules/physics.zig"));
    std.testing.refAllDecls(@import("modules/space.zig"));
    std.testing.refAllDecls(@import("modules/replica.zig"));
    std.testing.refAllDecls(@import("modules/props.zig"));
    std.testing.refAllDecls(@import("modules/terrain.zig"));
    std.testing.refAllDecls(@import("modules/gen.zig"));
    std.testing.refAllDecls(@import("modules/tilemap.zig"));
    std.testing.refAllDecls(@import("modules/path.zig"));
    std.testing.refAllDecls(@import("modules/fx.zig"));
    std.testing.refAllDecls(@import("tools/docs.zig"));
    std.testing.refAllDecls(@import("tools/scaffold.zig"));
}
