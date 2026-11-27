//! `moon2d new <dir> [template]` creates a game folder from a built-in template;
//! `moon2d gen <kind> <name> [--game dir]` adds a skeleton file (scene, entity, system, ui, data,
//! level) in the right folder. Templates live in src/templates/<name>/ and are embedded here;
//! "{{title}}" and "{{identity}}" in them are replaced.
const std = @import("std");
const engine = @import("../core/engine.zig");
const log = @import("../core/log.zig");

const File = struct { path: []const u8, data: []const u8 };
const Template = struct { name: []const u8, about: []const u8, files: []const File };

pub const templates = [_]Template{
    .{ .name = "blank", .about = "top-down movement in a walled room: the smallest moon.app game", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/blank/conf.lua") },
        .{ .path = "entities/player.lua", .data = @embedFile("../templates/blank/entities/player.lua") },
        .{ .path = "levels/start.lua", .data = @embedFile("../templates/blank/levels/start.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/blank/scenes/play.lua") },
    } },
    .{ .name = "platformer", .about = "side view: gravity, jumping, one-way platforms, pickups, an enemy, game over / victory", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/platformer/conf.lua") },
        .{ .path = "components.lua", .data = @embedFile("../templates/platformer/components.lua") },
        .{ .path = "entities/coin.lua", .data = @embedFile("../templates/platformer/entities/coin.lua") },
        .{ .path = "entities/player.lua", .data = @embedFile("../templates/platformer/entities/player.lua") },
        .{ .path = "entities/slime.lua", .data = @embedFile("../templates/platformer/entities/slime.lua") },
        .{ .path = "levels/garden.lua", .data = @embedFile("../templates/platformer/levels/garden.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/platformer/scenes/play.lua") },
    } },
    .{ .name = "rpg", .about = "top-down action RPG on moon.kit: stats, bag, equipment, loot, a quest, enemy AI", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/rpg/conf.lua") },
        .{ .path = "data/items.lua", .data = @embedFile("../templates/rpg/data/items.lua") },
        .{ .path = "data/loot.lua", .data = @embedFile("../templates/rpg/data/loot.lua") },
        .{ .path = "data/quests.lua", .data = @embedFile("../templates/rpg/data/quests.lua") },
        .{ .path = "entities/chest.lua", .data = @embedFile("../templates/rpg/entities/chest.lua") },
        .{ .path = "entities/elder.lua", .data = @embedFile("../templates/rpg/entities/elder.lua") },
        .{ .path = "entities/pickup.lua", .data = @embedFile("../templates/rpg/entities/pickup.lua") },
        .{ .path = "entities/player.lua", .data = @embedFile("../templates/rpg/entities/player.lua") },
        .{ .path = "entities/slime.lua", .data = @embedFile("../templates/rpg/entities/slime.lua") },
        .{ .path = "levels/village.lua", .data = @embedFile("../templates/rpg/levels/village.lua") },
        .{ .path = "rules.lua", .data = @embedFile("../templates/rpg/rules.lua") },
        .{ .path = "scenes/bag.lua", .data = @embedFile("../templates/rpg/scenes/bag.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/rpg/scenes/play.lua") },
        .{ .path = "tests/rules_test.lua", .data = @embedFile("../templates/rpg/tests/rules_test.lua") },
    } },
    .{ .name = "topdown", .about = "top-down arena shooter: mouse/stick aim, dash, waves of bats, pickups, best score", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/topdown/conf.lua") },
        .{ .path = "data/waves.lua", .data = @embedFile("../templates/topdown/data/waves.lua") },
        .{ .path = "entities/bat.lua", .data = @embedFile("../templates/topdown/entities/bat.lua") },
        .{ .path = "entities/bullet.lua", .data = @embedFile("../templates/topdown/entities/bullet.lua") },
        .{ .path = "entities/gem.lua", .data = @embedFile("../templates/topdown/entities/gem.lua") },
        .{ .path = "entities/player.lua", .data = @embedFile("../templates/topdown/entities/player.lua") },
        .{ .path = "levels/arena.lua", .data = @embedFile("../templates/topdown/levels/arena.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/topdown/scenes/play.lua") },
    } },
    .{ .name = "action", .about = "side-view brawler on moon.action: frame data, combo strings, dodge i-frames, waves of thugs", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/action/conf.lua") },
        .{ .path = "combat.lua", .data = @embedFile("../templates/action/combat.lua") },
        .{ .path = "data/waves.lua", .data = @embedFile("../templates/action/data/waves.lua") },
        .{ .path = "entities/hero.lua", .data = @embedFile("../templates/action/entities/hero.lua") },
        .{ .path = "entities/thug.lua", .data = @embedFile("../templates/action/entities/thug.lua") },
        .{ .path = "levels/street.lua", .data = @embedFile("../templates/action/levels/street.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/action/scenes/play.lua") },
    } },
    .{ .name = "shmup", .about = "side-scrolling shoot 'em up: enemy patterns, a boss-like tank, power-ups, bombs, lives", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/shmup/conf.lua") },
        .{ .path = "data/waves.lua", .data = @embedFile("../templates/shmup/data/waves.lua") },
        .{ .path = "entities/drone.lua", .data = @embedFile("../templates/shmup/entities/drone.lua") },
        .{ .path = "entities/enemy_shot.lua", .data = @embedFile("../templates/shmup/entities/enemy_shot.lua") },
        .{ .path = "entities/powerup.lua", .data = @embedFile("../templates/shmup/entities/powerup.lua") },
        .{ .path = "entities/ship.lua", .data = @embedFile("../templates/shmup/entities/ship.lua") },
        .{ .path = "entities/shot.lua", .data = @embedFile("../templates/shmup/entities/shot.lua") },
        .{ .path = "entities/tank.lua", .data = @embedFile("../templates/shmup/entities/tank.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/shmup/scenes/play.lua") },
    } },
    .{ .name = "td", .about = "tower defense on moon.kit.td: build/upgrade/sell towers, three targeting styles, waves", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/td/conf.lua") },
        .{ .path = "data/towers.lua", .data = @embedFile("../templates/td/data/towers.lua") },
        .{ .path = "data/waves.lua", .data = @embedFile("../templates/td/data/waves.lua") },
        .{ .path = "scenes/play.lua", .data = @embedFile("../templates/td/scenes/play.lua") },
    } },
    .{ .name = "turn_battle", .about = "turn-based battle on moon.kit.turns: party vs monsters, skills with MP, weaknesses, log", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/turn_battle/conf.lua") },
        .{ .path = "data/enemies.lua", .data = @embedFile("../templates/turn_battle/data/enemies.lua") },
        .{ .path = "data/party.lua", .data = @embedFile("../templates/turn_battle/data/party.lua") },
        .{ .path = "data/skills.lua", .data = @embedFile("../templates/turn_battle/data/skills.lua") },
        .{ .path = "scenes/battle.lua", .data = @embedFile("../templates/turn_battle/scenes/battle.lua") },
    } },
    .{ .name = "vn", .about = "visual novel on moon.dialogue: backgrounds, a character, choices, endings, backlog, save slots", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/vn/conf.lua") },
        .{ .path = "data/story.lua", .data = @embedFile("../templates/vn/data/story.lua") },
        .{ .path = "scenes/backlog.lua", .data = @embedFile("../templates/vn/scenes/backlog.lua") },
        .{ .path = "scenes/story.lua", .data = @embedFile("../templates/vn/scenes/story.lua") },
    } },
    .{ .name = "arena-online", .about = "online duel with rollback netcode (moon.netplay), local 2P, rooms with codes, a server room", .files = &.{
        .{ .path = "conf.lua", .data = @embedFile("../templates/arena-online/conf.lua") },
        .{ .path = "entities/duelist.lua", .data = @embedFile("../templates/arena-online/entities/duelist.lua") },
        .{ .path = "entities/match.lua", .data = @embedFile("../templates/arena-online/entities/match.lua") },
        .{ .path = "scenes/lobby.lua", .data = @embedFile("../templates/arena-online/scenes/lobby.lua") },
        .{ .path = "scenes/match.lua", .data = @embedFile("../templates/arena-online/scenes/match.lua") },
        .{ .path = "server/rooms/duel.lua", .data = @embedFile("../templates/arena-online/server/rooms/duel.lua") },
        .{ .path = "sim.lua", .data = @embedFile("../templates/arena-online/sim.lua") },
        .{ .path = "tests/sim_test.lua", .data = @embedFile("../templates/arena-online/tests/sim_test.lua") },
    } },
};

fn findTemplate(name: []const u8) ?Template {
    for (templates) |t| if (std.mem.eql(u8, t.name, name)) return t;
    return null;
}

fn listTemplates() void {
    log.info("templates:", .{});
    for (templates) |t| log.info("  {s: <12} {s}", .{ t.name, t.about });
}

fn substitute(a: std.mem.Allocator, data: []const u8, title: []const u8, identity: []const u8) ![]u8 {
    const t1 = try std.mem.replaceOwned(u8, a, data, "{{title}}", title);
    defer a.free(t1);
    return std.mem.replaceOwned(u8, a, t1, "{{identity}}", identity);
}

fn writeNew(dir: std.Io.Dir, path: []const u8, data: []const u8) !void {
    const io = engine.io;
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(io, parent);
    if (dir.statFile(io, path, .{})) |_| {
        log.err("{s} already exists; not overwriting", .{path});
        return error.Exists;
    } else |_| {}
    try dir.writeFile(io, .{ .sub_path = path, .data = data });
}

/// moon2d new <dir> [template]
pub fn newGame(path: []const u8, template_name: ?[]const u8) u8 {
    const io = engine.io;
    const a = engine.gpa;
    const t = findTemplate(template_name orelse "blank") orelse {
        log.err("unknown template '{s}'", .{template_name.?});
        listTemplates();
        return 1;
    };
    const cwd = std.Io.Dir.cwd();
    if (cwd.openDir(io, path, .{ .iterate = true })) |existing| {
        var d = existing;
        defer d.close(io);
        var it = d.iterate();
        if ((it.next(io) catch null) != null) {
            log.err("'{s}' exists and is not empty", .{path});
            return 1;
        }
    } else |_| {}
    cwd.createDirPath(io, path) catch |e| {
        log.err("cannot create '{s}': {s}", .{ path, @errorName(e) });
        return 1;
    };
    var dir = cwd.openDir(io, path, .{}) catch return 1;
    defer dir.close(io);

    // title from the folder name: "my_game" -> "My Game"
    const base = std.fs.path.basename(path);
    var title: std.ArrayList(u8) = .empty;
    defer title.deinit(a);
    var up = true;
    for (base) |ch| {
        if (ch == '_' or ch == '-' or ch == ' ') {
            title.append(a, ' ') catch return 1;
            up = true;
        } else {
            title.append(a, if (up) std.ascii.toUpper(ch) else ch) catch return 1;
            up = false;
        }
    }
    var ident: std.ArrayList(u8) = .empty;
    defer ident.deinit(a);
    for (base) |ch| ident.append(a, if (std.ascii.isAlphanumeric(ch)) std.ascii.toLower(ch) else '-') catch return 1;

    for (t.files) |f| {
        const data = substitute(a, f.data, title.items, ident.items) catch return 1;
        defer a.free(data);
        writeNew(dir, f.path, data) catch return 1;
    }
    log.info("created {s} from the '{s}' template", .{ path, t.name });
    log.info("run it:  moon2d {s}", .{path});
    return 0;
}

// ---------------------------------------------------------------- gen

const Skeleton = struct { kind: []const u8, dir: []const u8, text: []const u8 };

const skeletons = [_]Skeleton{
    .{ .kind = "scene", .dir = "scenes", .text =
    \\-- Scene "{{name}}": moon.app.go("{{name}}") opens it. Each visit gets a fresh self.
    \\return {
    \\  world = true,                 -- self.world (moon.world), updated and drawn for you
    \\  -- level = "{{name}}",         -- levels/{{name}}.lua|.ldtk|.tmj into the world
    \\  camera = { follow = "player" },
    \\  background = 0x1d2b53ff,
    \\
    \\  load = function(self, args)
    \\  end,
    \\
    \\  update = function(self, dt)
    \\  end,
    \\
    \\  hud = function(self)
    \\  end,
    \\}
    \\
    },
    .{ .kind = "entity", .dir = "entities", .text =
    \\-- Prefab "{{name}}": self.world:spawn("{{name}}", { x = 0, y = 0 }), or put it in a level legend.
    \\return {
    \\  tags = { "{{name}}" },
    \\  shape = { w = 12, h = 12, color = 0x41a6f6ff },   -- replace with sprite = "assets key"
    \\  body = { w = 12, h = 12 },                       -- collision box (feet at x, y)
    \\
    \\  on_spawn = function(e)
    \\  end,
    \\
    \\  update = function(e, dt)
    \\  end,
    \\
    \\  on_collide = function(e, other, hit)
    \\  end,
    \\}
    \\
    },
    .{ .kind = "system", .dir = "systems", .text =
    \\-- System "{{name}}": runs every tick for each entity that has all the components.
    \\return {
    \\  components = { "vel" },
    \\  order = 0,
    \\  update = function(e, dt, world)
    \\  end,
    \\}
    \\
    },
    .{ .kind = "ui", .dir = "ui", .text =
    \\-- Screen "{{name}}" (replaces a built-in screen of the same name): moon.app.push("{{name}}").
    \\return {
    \\  modal = true,
    \\  update = function(self, dt)
    \\    if moon.ui.back() then moon.app.back() end
    \\  end,
    \\  ui = function(self)
    \\    local ui = moon.ui
    \\    ui.begin()
    \\    ui.panel(80, 40, 160)
    \\    ui.label("{{name}}")
    \\    if ui.button("Back") then moon.app.back() end
    \\    ui.end_panel()
    \\    ui.finish()
    \\  end,
    \\}
    \\
    },
    .{ .kind = "data", .dir = "data", .text =
    \\-- Data table "{{name}}": moon.app.data.{{name}}[id] (rows keyed by id).
    \\return {
    \\  { id = "example", name = "Example" },
    \\}
    \\
    },
    .{ .kind = "room", .dir = "server/rooms", .text =
    \\-- Room "{{name}}" (moon2d serve): conf.lua server = { room = "{{name}}" } makes quick match use it.
    \\-- Authoritative: the room runs the world, clients send inputs and mirror it (moon.netplay).
    \\-- For 2-4 player action games, mode = "rollback" relays inputs instead (clients simulate).
    \\return {
    \\  mode = "authoritative",
    \\  players = 4,
    \\  -- level = "arena",              -- levels/arena.* loaded into room.world
    \\  linger = 30,                     -- seconds an empty room stays open
    \\
    \\  -- the player's entity; its prefab's apply_input(e, input, dt) moves it (server and prediction)
    \\  spawn_player = function(room, p)
    \\    return room.world:spawn("player", { x = 40 * p.index, y = 80 })
    \\  end,
    \\
    \\  on_join = function(room, p) room:message(nil, { kind = "joined", name = p.name }) end,
    \\  on_leave = function(room, p, reason) end,
    \\  on_message = function(room, p, msg) end,  -- session:message(msg) on a client
    \\  on_tick = function(room, dt) end,
    \\}
    \\
    },
    .{ .kind = "route", .dir = "server/routes", .text =
    \\-- Routes "{{name}}" (moon2d serve): HTTP endpoints next to the built-in services (docs/BACKEND.md).
    \\-- req: method, path, params, query, headers, body, json, user; res: json/text/error/status/header.
    \\local backend = require("moon.backend")
    \\
    \\return {
    \\  ["GET /api/{{name}}"] = function(req, res)
    \\    return { ok = true, query = req.query }
    \\  end,
    \\
    \\  ["POST /api/{{name}}"] = { auth = true, handler = function(req, res)
    \\    if not req.json then return res:error(400, "JSON body required") end
    \\    -- backend.db is the server database (tables: server/migrations/*.sql)
    \\    return { you = req.user.id, got = req.json }
    \\  end },
    \\}
    \\
    },
    .{ .kind = "level", .dir = "levels", .text =
    \\-- Level "{{name}}": scene field level = "{{name}}".
    \\return {
    \\  tile = 16,
    \\  legend = { ["#"] = "wall", P = "player" },
    \\  map = {
    \\    "####################",
    \\    "#                  #",
    \\    "#  P               #",
    \\    "#                  #",
    \\    "####################",
    \\  },
    \\}
    \\
    },
};

/// moon2d gen <kind> <name> [--game dir]
pub fn gen(kind: []const u8, name: []const u8, game_dir: []const u8) u8 {
    const a = engine.gpa;
    const sk = for (skeletons) |s| {
        if (std.mem.eql(u8, s.kind, kind)) break s;
    } else {
        log.err("unknown kind '{s}' (scene, entity, system, ui, data, level, room, route)", .{kind});
        return 1;
    };
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_') {
        log.err("name '{s}': use letters, digits and _", .{name});
        return 1;
    };
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(engine.io, game_dir, .{}) catch |e| {
        log.err("cannot open game folder '{s}': {s}", .{ game_dir, @errorName(e) });
        return 1;
    };
    defer dir.close(engine.io);
    const text = std.mem.replaceOwned(u8, a, sk.text, "{{name}}", name) catch return 1;
    defer a.free(text);
    var buf: [256]u8 = undefined;
    const path = std.fmt.bufPrint(&buf, "{s}/{s}.lua", .{ sk.dir, name }) catch return 1;
    writeNew(dir, path, text) catch return 1;
    log.info("created {s}/{s}", .{ game_dir, path });
    return 0;
}

test "templates substitute names" {
    const a = std.testing.allocator;
    const out = try substitute(a, "t={{title}} i={{identity}} t={{title}}", "My Game", "my-game");
    defer a.free(out);
    try std.testing.expectEqualStrings("t=My Game i=my-game t=My Game", out);
    try std.testing.expect(findTemplate("blank") != null);
    try std.testing.expect(findTemplate("nope") == null);
}
