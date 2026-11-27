# Quickstart

## 0. The fastest start: folders, no main.lua

```
moon2d new mygame              # templates: blank (default), platformer
moon2d mygame                  # title screen, then the game; Esc opens the pause menu
moon2d gen entity bat --game mygame       # also: scene, system, ui, data, level
```

A game made with `moon2d new` has no main.lua: `moon.app` runs it by convention.

```
mygame/
  conf.lua        title, size, start = "play", controls = { jump = { "space", "pad:a" } }, state = {...}
  scenes/*.lua    one scene per file (play.lua, shop.lua...); the built-in screens fill in the rest
  entities/*.lua  prefabs: plain data + functions; the file name is the prefab name
  systems/*.lua   systems over components (optional)
  components.lua  default values per component (optional)
  levels/*.lua    text maps, or levels/*.ldtk / *.tmj
  data/*.lua      content tables (items, enemies...) -> moon.app.data.items
  locale/*.lua    translations; ui/theme.lua restyles the built-in screens
  assets/         images, Aseprite exports, sounds, music, fonts by key ("hero", "sfx.hit")
```

A scene declares what it needs; every visit gets a fresh `self`, so restarting is free:

```lua
-- scenes/play.lua
return {
  world = { gravity = 600 },          -- self.world: entities updated and drawn for you
  level = "garden",                   -- levels/garden.lua (or .ldtk/.tmj) spawned into the world
  camera = { follow = "player" },     -- self.camera, kept inside the level
  music = "music.forest",
  load = function(self) moon.hud.banner("Garden", "collect the coins") end,
  update = function(self, dt)
    if self.world:count("coin") == 0 then moon.app.go("victory") end
  end,
  hud = function(self) moon.hud.text("Coins " .. moon.app.state.coins, "top-right") end,
}
```

An entity is plain data (saved, copied, sent over the network) with behavior from its prefab:

```lua
-- entities/slime.lua
return {
  tags = { "enemy" },
  sprite = "slime",                   -- or anim = { name = "slime", play = "idle" }, or a shape
  body = { w = 12, h = 8 },           -- collision box, feet at (x, y)
  vel = { x = 30, y = 0 },            -- moved with collision and gravity
  health = { hp = 3, max = 3 },
  on_collide = function(e, other, hit)
    if hit.nx ~= 0 then e.vel.x = -e.vel.x end
    if other and other:is("player") then other:damage(1, e) end
  end,
  on_death = function(e) moon.effects.play("fx.puff", e.x, e.y) end,
}
```

```lua
-- levels/garden.lua: one character per 16px cell
return {
  tile = 16,
  legend = { ["#"] = "wall", ["="] = "oneway", P = "player", c = "coin", s = "slime" },
  map = { "##########", "#P  c  s #", "##########" },
}
```

Gameplay systems come from `moon.kit` (see `src/runtime/moon/kit.lua` for the list). They work on
plain tables you keep in entity fields or `moon.app.state`, and read content from `data/*.lua`:

```lua
-- data/items.lua: { { id = "sword", name = "Iron sword", slot = "weapon", stats = { atk = 4 } }, ... }
local kit = moon.kit
e.stats = kit.stats.new({ atk = 4, def = 1, max_hp = 40 }, { hp = "max_hp" })
e.inventory = kit.inventory.new(15)
kit.inventory.add(e.inventory, "sword")
kit.equipment.equip_from(e.equipment, e.inventory, 1, e.stats)      -- +4 atk while equipped
local hit = kit.combat.damage(e.stats, foe.stats, { power = 2, crit = 0.1 }, rng)
for _, d in ipairs(kit.loot.roll("slime", rng)) do ... end           -- data/loot.lua
kit.quests.watch(moon.app.state.quests, self.world)                   -- deaths advance "kill" goals
```

`moon2d new mygame rpg` builds a small action RPG out of them (quest, loot, bag screen, AI).

Built in: title, pause (Esc / Start), settings (volume, fullscreen, language, screen shake,
flashes), key and gamepad rebinding, save slots with autosave, game over / victory with retry,
credits, a loading screen and yes/no dialogs (`moon.app.push("confirm", { text, yes })`). Replace
one with `scenes/<name>.lua`. Saving stores the gameplay scene, its world and `moon.app.state`;
hot reload keeps the running scene and world. Everything below still applies: a main.lua with
callbacks works as before, and `conf.app = true` runs the folders alongside it.

Tools while you work: F2 opens the editor (pause, step, inspect and change fields, drag and spawn
entities, undo, "Save level" writes `levels/<name>.lua`), F4 the profiler. From the shell:
`moon2d assets search slime` / `moon2d assets add <id> --game mygame` (moon asset library),
`moon2d check mygame`, `moon2d test mygame` (tests/*.lua and tests/replays/*.rec; record one with
`moon2d mygame --record mygame/tests/replays/run.rec -- play`), `moon2d locale mygame export`,
`zig build release -Dgame=mygame`. Drop `.aseprite` files into assets/: tags become animations.

## 1. A game is a folder

```
mygame/
  conf.lua      optional settings
  main.lua      the game
  assets…       images, sounds, maps, fonts, JSON — any layout you like
```

Run it with `moon2d mygame` (or `zig build run -- mygame`). Edit and save any file while it runs: Lua
changes reload the game, image/sound/font changes reload in place.

## 2. conf.lua

```lua
return {
  title = "My Game",
  width = 320, height = 180,      -- virtual resolution you draw in
  scale = 4,                      -- initial window scale
  scale_mode = "pixel",           -- "pixel" (integer scaling) | "fit" | "stretch" | "none"
  filter = "nearest",             -- "nearest" for pixel art, "linear" for smooth art
  tick_rate = 60,                 -- fixed update rate; 0 = one variable update per frame
  identity = "my-game",           -- save folder name
  font = "fonts/pixel.ttf",       -- default font (optional; CJK fonts work)
  font_size = 10,
  hires_text = false,             -- draw text at window resolution (sharp CJK in low-res games;
                                  -- such text is composited above the canvas)
  debug = true,                   -- debug overlay (F1 stats, ` console, F3 shapes)
  seed = nil,                     -- fixed random seed (nil = random each run)
}
```

## 3. Callbacks

```lua
function moon.load(args) end       -- once; args = extra command-line arguments
function moon.update(dt) end       -- fixed tick (deterministic)
function moon.frame(dt) end        -- once per rendered frame (variable dt)
function moon.draw(alpha) end      -- alpha = interpolation between the last two ticks
function moon.overlay() end        -- window-space drawing on top of everything
function moon.quit() end
function moon.reload(state) end    -- after a hot reload (moon.state survives reloads)
function moon.hash() end           -- optional: state hash for replay verification
```

The Lua side of the loop is `src/runtime/moon/boot.lua` — read it to see exactly what happens.

## 4. Drawing

```lua
local g = moon.gfx
local hero = g.image("hero.png")                 -- cached, hot-reloaded
g.clear("#1d2b53")
g.set_color("white")                             -- 0xRRGGBBAA, "#hex", name or {r,g,b,a}
g.draw(hero, x, y, rotation, sx, sy, ox, oy)     -- negative scale flips
g.draw_quad(hero, qx, qy, qw, qh, x, y)
g.rect("fill", x, y, w, h, radius)
g.print("Score: 10", 8, 8, { size = 10, align = "center", width = 100 })
g.push(); g.translate(x, y); g.rotate(a); g.pop()

local cv = g.canvas(64, 64)                      -- off-screen target
cv:render(function() g.circle("fill", 32, 32, 20) end, "black")

local sh = g.shader([[
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  return texture(tex, uv) * color * vec4(1.0, 0.5, 0.5, 1.0);
}]])
g.set_shader(sh) ... g.set_shader()
g.set_post(moon.post.crt(), moon.post.vignette())   -- whole-screen effects
```

Many sprites of one texture: `local b = g.batch(img); b:add(x, y); b:draw()`.

## 5. Input

```lua
moon.input.bind("left",  { "left", "a", "pad:dpleft", "axis:leftx-" })
moon.input.bind("jump",  { "space", "pad:a" })
moon.input.down("left"); moon.input.pressed("jump", 6); moon.input.consume("jump")
local x, y = moon.input.vector("left", "right", "up", "down")
local mx, my = moon.input.mouse()                -- in virtual coordinates
```

`consume(action)` also hides that press from raw queries (`key_pressed`, `pad_pressed`, `moon.ui`) for
the rest of the tick, so the key that opens a menu is not read again as the menu's "back".

Recording: `moon2d mygame --record run.rec`, replay with `--replay run.rec` (exit code 2 if the state
diverges from the recording when `moon.hash` is defined).

## 6. Worlds and maps

```lua
local map = moon.tilemap.load("level.ldtk")      -- or a Tiled .tmj
local world = moon.physics.world()
local cells, cols, rows, size = map:grid("Collision")
world:set_tiles(cols, rows, size, size, cells, { solid = { 1 }, oneway = { 2 } })
local body = world:add(x, y, 10, 14, { kind = "actor", data = player })
local nx, ny, hits = world:move(body, vx * dt, vy * dt)
for _, e in ipairs(map:entities()) do spawn(e.name, e.x, e.y, e.fields) end
```

A complete platformer controller (coyote time, jump buffer, corner correction, one-way drop-through):
`moon.platformer.new(world, x, y, w, h)` — see `examples/platformer`.

## 7. Structure

- `moon.scene.switch(Scene, { transition = "fade" })`, `push`, `pop`
- `moon.timer.after(1, fn)`, `moon.timer.script(function(wait) wait(1) ... end)`
- `moon.tween.to(obj, 0.3, { x = 10 }, { ease = "out_back" })`
- `moon.ecs.world()`, `moon.fsm.new(owner, states, "idle")`, `moon.bt.new(tree)`
- `moon.event.on("hit", fn)`, `moon.class("Enemy", Base)`, `moon.undo.new()`

## 8. Story, dialogue, text

```lua
local story = moon.story.new()
story:set("karma", 3); story:tag("met_witch")
local d = moon.dialogue.new("dialogue/witch.json", { story = story })
local box = moon.dialogue.box(d)                 -- typewriter box with choices
d:start("start"); box:update(dt); box:draw()
moon.locale.load("zh", "locales/zh.json"); moon.locale.set("zh"); moon.locale.t("menu.start")
```

## 9. Saving

```lua
moon.save.provider("player", function() return { hp = p.hp } end, function(d) p.hp = d.hp end)
moon.save.write("slot1", { title = "Forest" })   -- atomic, checksummed, previous kept as .bak
moon.save.read("slot1")
local settings = moon.save.settings_read({ volume = 1 })
```

## 10. Debugging

- **F1** stats and watches (`moon.debug.watch("hp", function() return p.hp end)`)
- **`** console: run Lua while the game runs (`= player.x` prints a value)
- **F3** collision shapes of worlds registered with `moon.debug.world(world, camera)`
- **F5** reload, **F12** screenshot
- Errors show a screen with the traceback; fix the file and save to continue.

## 11. Tests

Put `*.lua` files using `moon.test` in a folder and run `moon2d --test thatfolder` (headless):

```lua
local t = moon.test
t.describe("inventory", function()
  t.it("stacks items", function() t.expect(add(2, 3)).to_be(5) end)
end)
```

## 12. Editor completion

Run `zig build docs` and point LuaLS at `docs/` (the repository's `.luarc.json` already does).

## 13. Shipping

- Windows: `zig build pack -Dgame=mygame -Dgui=true -Doptimize=ReleaseFast` → `zig-out/bin/game.exe`
- Web: `zig build web -Dtarget=wasm32-emscripten -Dgame=mygame -Doptimize=ReleaseSmall` and upload
  `zig-out/web/mygame/`. Web builds cannot use system fonts: ship a font (and set `font` in
  conf.lua) if you need non-ASCII text.
