//! The Lua runtime library, embedded into the executable. A game can override any module by shipping
//! a file with the same path (e.g. moon/ui.lua) — the game's files are searched first.
const std = @import("std");

const files = .{
    .{ "moon.action", @embedFile("moon/action.lua") },
    .{ "moon.anim", @embedFile("moon/anim.lua") },
    .{ "moon.app", @embedFile("moon/app.lua") },
    .{ "moon.assets", @embedFile("moon/assets.lua") },
    .{ "moon.bgm", @embedFile("moon/bgm.lua") },
    .{ "moon.boot", @embedFile("moon/boot.lua") },
    .{ "moon.bt", @embedFile("moon/bt.lua") },
    .{ "moon.camera", @embedFile("moon/camera.lua") },
    .{ "moon.class", @embedFile("moon/class.lua") },
    .{ "moon.controls", @embedFile("moon/controls.lua") },
    .{ "moon.cutscene", @embedFile("moon/cutscene.lua") },
    .{ "moon.data", @embedFile("moon/data.lua") },
    .{ "moon.debug", @embedFile("moon/debug.lua") },
    .{ "moon.dialogue", @embedFile("moon/dialogue.lua") },
    .{ "moon.ecs", @embedFile("moon/ecs.lua") },
    .{ "moon.effects", @embedFile("moon/effects.lua") },
    .{ "moon.event", @embedFile("moon/event.lua") },
    .{ "moon.feel", @embedFile("moon/feel.lua") },
    .{ "moon.fsm", @embedFile("moon/fsm.lua") },
    .{ "moon.grid", @embedFile("moon/grid.lua") },
    .{ "moon.hud", @embedFile("moon/hud.lua") },
    .{ "moon.inspect", @embedFile("moon/inspect.lua") },
    .{ "moon.level", @embedFile("moon/level.lua") },
    .{ "moon.locale", @embedFile("moon/locale.lua") },
    .{ "moon.platformer", @embedFile("moon/platformer.lua") },
    .{ "moon.post", @embedFile("moon/post.lua") },
    .{ "moon.prefs", @embedFile("moon/prefs.lua") },
    .{ "moon.save", @embedFile("moon/save.lua") },
    .{ "moon.scene", @embedFile("moon/scene.lua") },
    .{ "moon.screens", @embedFile("moon/screens.lua") },
    .{ "moon.story", @embedFile("moon/story.lua") },
    .{ "moon.test", @embedFile("moon/test.lua") },
    .{ "moon.timer", @embedFile("moon/timer.lua") },
    .{ "moon.tween", @embedFile("moon/tween.lua") },
    .{ "moon.ui", @embedFile("moon/ui.lua") },
    .{ "moon.undo", @embedFile("moon/undo.lua") },
    .{ "moon.util", @embedFile("moon/util.lua") },
    .{ "moon.vec", @embedFile("moon/vec.lua") },
    .{ "moon.world", @embedFile("moon/world.lua") },
};

const map = blk: {
    var kvs: [files.len]struct { []const u8, []const u8 } = undefined;
    for (files, 0..) |f, i| kvs[i] = .{ f[0], f[1] };
    break :blk std.StaticStringMap([]const u8).initComptime(kvs);
};

pub fn get(name: []const u8) ?[]const u8 {
    return map.get(name);
}

pub fn names() []const []const u8 {
    return map.keys();
}
