# Game folder conventions

A moon2d game is a folder. When there is no `main.lua`, or when `conf.lua` says `app = true`,
`moon.app` runs it.

The order is:
1. Read `conf.lua`.
2. Index `assets/`.
3. Load the components, prefabs, systems, data tables and translations.
4. Show the title screen.
5. Open the start scene.

Every folder is optional.

```
mygame/
  conf.lua              settings (below)
  main.lua              optional glue; runs before moon.app when conf.app = true
  components.lua        return { health = { hp = 10, max = 10 }, ... }  component defaults
  entities/*.lua        prefabs: file name = prefab name               (WORLD.md)
  systems/*.lua         systems: file name = system name               (WORLD.md)
  scenes/*.lua          scenes: file name = scene name                 (below)
  levels/*.lua|.ldtk|.tmj   maps; entities in them spawn prefabs       (WORLD.md)
  data/*.lua|.json      content tables: moon.app.data.<file>           (KITS.md)
  locale/<lang>.lua|.json   translations: moon.locale.t("key")
  ui/<screen>.lua       replaces a built-in screen; ui/theme.lua restyles them
  assets/               images, .aseprite, sounds, music, fonts: moon.assets by key
  server/               rooms/*.lua, routes/*.lua, migrations/*.sql  (NETWORKING.md, BACKEND.md)
  mods/<name>/          mounted over the game when enabled in settings
  tests/*.lua, tests/replays/*.rec    moon2d test <game>
```

`moon2d new mygame <template>` creates a working game. There are ten templates: `blank`,
`platformer`, `rpg`, `topdown`, `action`, `shmup`, `td`, `turn_battle`, `vn` and `arena-online`.
`moon2d gen <kind> <name>` adds a commented file of one kind: `scene`, `entity`, `system`, `ui`,
`data`, `level`, `room` or `route`.

## conf.lua

Engine fields:

| field | meaning |
|---|---|
| `title`, `identity` | window title; `identity` names the save folder |
| `width`, `height`, `scale` | virtual resolution and initial window scale |
| `scale_mode`, `filter`, `resizable`, `vsync`, `fullscreen`, `high_dpi`, `msaa` | window and presentation |
| `fps`, `tick_rate`, `max_ticks_per_frame` | frame cap, fixed update rate (60), catch-up limit |
| `font`, `font_size`, `hires_text` | default font; `hires_text` draws text at window resolution, so small text stays sharp |
| `audio`, `debug`, `hot_reload`, `seed`, `exit_key` | switches; `seed` fixes `moon.seed` |

Fields for `moon.app`:

| field | meaning |
|---|---|
| `start` | the first gameplay scene (default `play`) |
| `title_screen`, `subtitle`, `title_image`, `menu` | the built-in title screen. `menu = { { text = "Co-op", text_key = "menu.coop", scene = "coop", args = {} } }` adds entries |
| `controls` | `{ action = { "key", "pad:a", "mouse:left", "axis:leftx+" } }` added to the default actions (`left right up down confirm cancel pause menu`). Players can rebind them in the settings |
| `state` | initial `moon.app.state`, the game-wide data that is saved |
| `saves`, `save_version` | `saves = false` hides the save slots; the version enables migrations |
| `lang` | default language (the player can pick another in the settings) |
| `preload` | assets loaded behind a loading screen before the title |
| `transition`, `background`, `credits` | default scene transition, clear color, credits lines |
| `online` | `{ url = "https://...", enabled = true }` for moon.online (BACKEND.md) |
| `server` | everything `moon2d serve` reads (NETWORKING.md, BACKEND.md) |
| `app` | `true` runs the folders even though there is a `main.lua` |

## Scenes

A scene file returns a table. Each visit makes a fresh instance (`self`), so restarting is free and
nothing leaks between visits.

```lua
return {
  title = "Village",                     -- shown in save slots
  world = true,                          -- self.world (moon.world), updated and drawn for you
  level = "village",                     -- loaded into the world: self.level
  level_opts = { solid = { 1 } },        -- moon.level options
  camera = { follow = "player", smooth = 8, lookahead = 0.2, zoom = 1 },  -- self.camera
  music = "music.forest", background = 0x1d2b53ff,
  state = { score = 0 },                 -- copied into self.state; saved with the scene
  modal = false,                         -- true: draw the scene below (menus, dialogs)
  pausable = true,                       -- Esc opens the pause menu (default: scenes with a world)

  load = function(self, args) end,       -- after the world, level and camera exist
  update = function(self, dt) end,       -- before the world updates
  late_update = function(self, dt) end,  -- after it (checks between entities that moved)
  draw_back = function(self) end,        -- world space, before the level and entities
  draw = function(self) end,             -- world space, after them
  hud = function(self) end,              -- screen space
  ui = function(self) end,               -- the sharp UI layer above everything (moon.ui)
  exit = function(self) end,
}
```

Scene functions you can call:

| function | what it does |
|---|---|
| `moon.app.go(name, args)` | replaces the stack. Calling it again for the same scene during its transition does nothing, so it is safe to call from `update` |
| `moon.app.push(name, args)` / `moon.app.back()` | opens a scene on top / closes it |
| `moon.app.current()` | the scene on top |
| `moon.app.world()` | the world of the current gameplay scene |
| `moon.app.retry()`, `moon.app.go_title()`, `moon.app.new_game()` | restart, title, new game |
| `moon.app.save_game(slot)`, `moon.app.load_game(slot)`, `moon.app.autosave()` | saves |

`self.timer` holds timers and scripts that end with the visit: `self.timer:after(2, fn)` and
`self.timer:script(function(wait) ... end)`.

## Built-in screens

`moon.screens` provides these screens, drawn in the UI layer and usable with mouse, keyboard and
gamepad:
- `title`, `pause`, `settings` (video, audio buses, language, accessibility, controls), `rebind`,
  `slots`, `confirm`, `gameover`, `victory`, `credits`, `loading` and `mods`.

How to use them:
- Open them by name: `moon.app.go("gameover", { title = "You fell", lines = { "Score 120" } })`.
- To replace one, add a file with the same name under `ui/`.
- To restyle all of them, use `ui/theme.lua`.

## Saving

A save holds the scene name, its arguments and state, `moon.app.state`, and the scene's world.
Fields whose names start with `_` are left out. Prefabs rebuild their runtime parts in
`on_load(e)`.

Other systems join the save file with `moon.save.provider(name, save_fn, load_fn)`.

Small settings and records go in `moon.prefs.get/set/best`.

## Input

- `moon.input.pressed(action, buffer_ticks)` sees a press made a few ticks early.
- After a menu closes, actions are ignored for two ticks, so the last menu press does not reach
  the game.
- `moon.input.vector("left", "right", "up", "down")` gives an analog direction.
- Rebinding is part of the settings screen.

## Localization

- `locale/en.json` with `{ "ui": { "start": "Start" } }` is read as `moon.locale.t("ui.start")`.
- `{name}` placeholders are filled from a table: `t("hello", { name = "Ada" })`.
- Dialogue nodes, quests (`text_key`, `title_key`) and title menu entries take keys.
- `moon2d locale <game> export|import` exchanges every string as one CSV.
