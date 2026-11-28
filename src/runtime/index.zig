//! The Lua runtime library, embedded into the executable. A game can override any module by shipping
//! a file with the same path (e.g. moon/ui.lua) — the game's files are searched first.
const std = @import("std");

const files = .{
    .{ "moon.action", @embedFile("moon/action.lua") },
    .{ "moon.anim", @embedFile("moon/anim.lua") },
    .{ "moon.app", @embedFile("moon/app.lua") },
    .{ "moon.assets", @embedFile("moon/assets.lua") },
    .{ "moon.backend", @embedFile("moon/backend.lua") },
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
    .{ "moon.editor", @embedFile("moon/editor.lua") },
    .{ "moon.effects", @embedFile("moon/effects.lua") },
    .{ "moon.event", @embedFile("moon/event.lua") },
    .{ "moon.feel", @embedFile("moon/feel.lua") },
    .{ "moon.fsm", @embedFile("moon/fsm.lua") },
    .{ "moon.grid", @embedFile("moon/grid.lua") },
    .{ "moon.hud", @embedFile("moon/hud.lua") },
    .{ "moon.inspect", @embedFile("moon/inspect.lua") },
    .{ "moon.kit", @embedFile("moon/kit.lua") },
    .{ "moon.kit.abilities", @embedFile("moon/kit/abilities.lua") },
    .{ "moon.kit.ai", @embedFile("moon/kit/ai.lua") },
    .{ "moon.kit.cards", @embedFile("moon/kit/cards.lua") },
    .{ "moon.kit.checkpoint", @embedFile("moon/kit/checkpoint.lua") },
    .{ "moon.kit.combat", @embedFile("moon/kit/combat.lua") },
    .{ "moon.kit.crafting", @embedFile("moon/kit/crafting.lua") },
    .{ "moon.kit.dice", @embedFile("moon/kit/dice.lua") },
    .{ "moon.kit.equipment", @embedFile("moon/kit/equipment.lua") },
    .{ "moon.kit.inventory", @embedFile("moon/kit/inventory.lua") },
    .{ "moon.kit.ledger", @embedFile("moon/kit/ledger.lua") },
    .{ "moon.kit.loot", @embedFile("moon/kit/loot.lua") },
    .{ "moon.kit.progress", @embedFile("moon/kit/progress.lua") },
    .{ "moon.kit.quests", @embedFile("moon/kit/quests.lua") },
    .{ "moon.kit.shop", @embedFile("moon/kit/shop.lua") },
    .{ "moon.kit.stats", @embedFile("moon/kit/stats.lua") },
    .{ "moon.kit.status", @embedFile("moon/kit/status.lua") },
    .{ "moon.kit.tactics", @embedFile("moon/kit/tactics.lua") },
    .{ "moon.kit.td", @embedFile("moon/kit/td.lua") },
    .{ "moon.kit.turns", @embedFile("moon/kit/turns.lua") },
    .{ "moon.kit.wallet", @embedFile("moon/kit/wallet.lua") },
    .{ "moon.kit.waves", @embedFile("moon/kit/waves.lua") },
    .{ "moon.level", @embedFile("moon/level.lua") },
    .{ "moon.locale", @embedFile("moon/locale.lua") },
    .{ "moon.netplay", @embedFile("moon/netplay.lua") },
    .{ "moon.luadata", @embedFile("moon/luadata.lua") },
    .{ "moon.platformer", @embedFile("moon/platformer.lua") },
    .{ "moon.post", @embedFile("moon/post.lua") },
    .{ "moon.online", @embedFile("moon/online.lua") },
    .{ "moon.prefs", @embedFile("moon/prefs.lua") },
    .{ "moon.prof", @embedFile("moon/prof.lua") },
    .{ "moon.save", @embedFile("moon/save.lua") },
    .{ "moon.scene", @embedFile("moon/scene.lua") },
    .{ "moon.screens", @embedFile("moon/screens.lua") },
    .{ "moon.server", @embedFile("moon/server.lua") },
    .{ "moon.story", @embedFile("moon/story.lua") },
    .{ "moon.test", @embedFile("moon/test.lua") },
    .{ "moon.timer", @embedFile("moon/timer.lua") },
    .{ "moon.tools", @embedFile("moon/tools.lua") },
    .{ "moon.tween", @embedFile("moon/tween.lua") },
    .{ "moon.ui", @embedFile("moon/ui.lua") },
    .{ "moon.undo", @embedFile("moon/undo.lua") },
    .{ "moon.util", @embedFile("moon/util.lua") },
    .{ "moon.vec", @embedFile("moon/vec.lua") },
    .{ "moon.world", @embedFile("moon/world.lua") },
    .{ "moon.worldgen", @embedFile("moon/worldgen.lua") },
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
