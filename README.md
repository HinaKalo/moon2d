# moon2d

A pure-code 2D game framework: **raylib** (via raylib-zig) for the platform layer, **Zig** for the
runtime, **Lua 5.4** for the game. No editor, no scene files, no hidden UI: a game is a folder of Lua
scripts and assets, and every part of the engine — including the main loop — is code you can read.

```lua
-- main.lua
function moon.load()
  moon.input.bind("jump", { "space", "pad:a" })
end

function moon.update(dt)            -- fixed 60 Hz, deterministic
  if moon.input.pressed("jump", 6) then jump() end   -- 6-tick input buffer
end

function moon.draw()
  moon.gfx.clear("#1d2b53")
  moon.gfx.print("hello, moon2d  你好", 8, 8)
end
```

```
zig build run -- examples/platformer
```

Or start from folders, without main.lua (`moon2d new mygame`): scenes, prefabs and levels are files,
and the title screen, pause menu, settings, rebinding, save slots and game over are built in.

## Features

| Area | What you get |
|---|---|
| Runtime | One executable runs any game folder or `.pak`; hot reload of Lua, data, maps and assets; error screen with traceback; fixed-step update with interpolation; deterministic input recording/replay with state-hash verification; bit-identical simulation on desktop and web (own math library, fixed hash seed) |
| Graphics | Virtual resolution with pixel-perfect scaling, sprites, quads, sprite batches, shapes, transforms, canvases, blend modes, scissor, shaders in a portable `effect()` dialect (GL 3.3 and WebGL), post-processing chain, screenshots |
| Text | TTF fonts with glyphs rasterized on demand at the exact size drawn (CJK works out of the box; system font fallback on desktop), optional window-resolution text for low-resolution games (`hires_text`), outlines, wrapping, alignment |
| Input | Action mapping over keyboard/mouse/gamepads, tick-accurate edges, input buffering, analog axes with deadzone, rebinding helper, text input, touch |
| Audio | Polyphonic sounds, streamed music with fades, volume buses, a procedural sound-effect synthesizer |
| World | LDtk and Tiled maps (layers, IntGrid, entities, properties), swept AABB collision with one-way platforms, triggers, tile grids, raycasts, spatial queries |
| AI & grids | A* and flow fields on square/hex grids, movement ranges, line of sight, behavior trees, state machines |
| Effects | Particle emitters, 2D lights with shadows, camera shake/zoom/follow, scene transitions |
| Action & hit feel | Frame-data movesets with hit/cancel windows, i-frames, armor and root motion, input buffer and a priority move graph (`moon.action`); hitstop, slow motion, hit flash, view kick/zoom, impact frames, damage popups, afterimages (`moon.feel`) |
| Game structure | Scenes, ECS, timers and coroutine scripts, tweens, events, classes, undo/redo, cutscenes |
| App framework | `moon.app` runs a game from folders (scenes/, entities/, levels/, data/, assets/) with no main.lua; entities as plain data with prefabs, components, systems, collision bodies, sprites/animations and save/load/snapshot/hash (`moon.world`); text, LDtk and Tiled levels (`moon.level`); assets by key (`moon.assets`); built-in title, pause, settings, rebinding, save slots, game over and credits screens (`moon.screens`) drawn in a sharp UI layer; prefs, controls, HUD pieces, one-shot effects; `moon2d new` / `moon2d gen` |
| Gameplay kits | `moon.kit.*` on plain data, content from data tables: stats with sourced modifiers and pools, levels/XP, buffs and debuffs, damage formula with defense/resistances/crits, abilities with cooldowns/costs/charges, inventory, equipment, wallet, shops, crafting (timed, stations), loot tables, a once-only ledger, quests driven by events, spawn waves, rollback-safe enemy AI (wander/patrol/melee/ranged/flee with attack tokens), achievements and statistics, checkpoints and difficulty assists; genre kits: dice, card decks, turn-based battles with rule modules, tower defense, grid tactics with forecasts and AI; HUD widgets (cooldowns, inventory grid, tooltips, minimap, quest tracker) |
| Narrative | Dialogue graphs with conditions/actions, story blackboard with arcs, localization with plurals, typewriter dialogue box |
| Data & saves | JSON, deterministic binary encoding with deep copy/equal/diff/patch and stable hashes (`moon.pack`), data tables with schema/reference validation, atomic checksummed saves with backup and migrations, settings |
| Online | Asynchronous HTTP(S) requests (`moon.http`; worker threads on desktop, fetch on the web; responses recorded for replays), `wait.await` in coroutine scripts |
| UI | Immediate-mode UI (mouse/keyboard/gamepad), nine-slice skins, debug overlay with console, stats, shape view |
| Tools | `.aseprite` files loaded directly (layers, tags, slices); in-game editor (F2: pause/step/speed, entity inspector, drag, spawn, undo, write levels and data tables back); profiler (F4, chrome trace export); mods (`mods/<name>/`, toggled in settings); `check`, `test`, `locale` and asset library commands |
| Shipping | Windows executable, single-file packed games, Web (wasm) bundles, headless mode for tests/CI |

## Build

Requirements: **Zig 0.17.1**. Dependencies (raylib-zig 6.2, Lua 5.4.9, emsdk for the web) are
fetched by `zig build`.

| Command | Result |
|---|---|
| `zig build` | `zig-out/bin/moon2d.exe` |
| `zig build run -- <game_dir> [-- game args]` | run a game |
| `zig build test` | Zig unit tests + headless Lua tests (`tests/lua`) |
| `zig build docs` | `docs/moon.d.lua` (LuaLS annotations) and `docs/API.md` |
| `zig build pack -Dgame=<dir> [-Dgui=true -Doptimize=ReleaseFast]` | standalone `zig-out/bin/game.exe` with the game inside |
| `zig build web -Dtarget=wasm32-emscripten -Dgame=<dir> -Doptimize=ReleaseSmall` | `zig-out/web/<game>/index.html` |
| `zig build web-smoke -Dtarget=wasm32-emscripten -Dgame=<dir>` | run the wasm build headless under Node (CI) |
| `zig build web-check -Dtarget=wasm32-emscripten` | verify Lua error handling inside wasm |
| `moon2d new <dir> [blank\|platformer\|rpg]` | create a game from a template (no main.lua) |
| `moon2d gen <scene\|entity\|system\|ui\|data\|level> <name> [--game dir]` | add a skeleton file |
| `moon2d assets search <words> [--category c]` / `moon2d assets add <id...> [--game dir]` | find and add assets from the moon asset library (checked by sha256; animated strips get an animation spec; credits recorded) |
| `moon2d check <game>` | check data tables, prefabs, scenes, levels, asset references and translations (exit 1 on errors) |
| `moon2d test <game>` | run the game's `tests/*.lua` and replay `tests/replays/*.rec` |
| `moon2d locale <game> export\|import [file.csv]` | all translations as one CSV (keys used in code included) and back |
| `zig build release -Dgame=<dir>` | `zig-out/release/<game>/`: a single-file Windows exe (no console, ReleaseFast) and the web bundle |

The web build needs the Emscripten SDK once (≈1 GB, kept inside `zig-pkg/`):
`cd zig-pkg/N-V-__8AAJl1DwBezhYo_VE6f53mPVm00R-Fk28NPW7P14EQ && python emsdk.py install 4.0.9 && python emsdk.py activate 4.0.9`.

Command-line options of `moon2d`: `--headless`, `--frames N`, `--screenshot out.png`,
`--record f.rec`, `--replay f.rec`, `--mount dir` (extra read-only mount, repeatable), `--save-dir dir`, `--test dir`,
`--pack dir out.exe`, `--gen-types dir`.

## Examples

| Folder | Genre | Shows |
|---|---|---|
| `examples/hello` | — | the smallest game |
| `examples/starter` | platformer | no main.lua: `moon.app` folders, prefabs, a text level, built-in menus and saves |
| `examples/platformer` | platformer | LDtk level, `moon.platformer` controller, triggers, animation, particles, camera, scenes |
| `examples/shmup` | vertical shooter | sprite batches, bullet patterns as coroutines, boss, bloom/CRT post effects |
| `examples/topdown_rpg` | RPG | dialogue + story conditions, quest, EN/中文 localization, day/night lights, saves, UI menu |
| `examples/action` | side-scrolling action | 竹庭剑影: `moon.action` move graph with six contextual auto-moves (mashing still chains), deflects, perfect dodge + witch time, juggles, posture breaks, style ranks, a two-phase boss; `moon.feel` hit feel; art and audio from the moon asset library |
| `examples/puzzle_sokoban` | puzzle | grid levels, undo/redo, tweens, progress saving |
| `examples/tactics` | turn-based tactics | hex grid, movement ranges, A*, line of sight, enemy AI |
| `examples/card_vn` | visual novel + cards | branching story in Chinese, deck-building card duel, scene stack |
| `examples/gallery` | — | every drawing feature on one screen |
| `examples/bunnymark` | benchmark | 100k sprites at 60 fps (`-- 100000`, ReleaseFast) |

## Documentation

- [docs/QUICKSTART.md](docs/QUICKSTART.md) — making a game, step by step
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — how the engine is built and how to extend it
- [docs/API.md](docs/API.md) — native API reference (generated)
- `src/runtime/moon/*.lua` — the Lua runtime library; each file starts with usage notes

## Layout

```
build.zig, build.zig.zon
src/
  main.zig              CLI entry
  core/                 app (main loop), engine context, vfs, log, web glue
  lua/                  Lua C API declarations, binding generator, VM
  modules/              native modules exposed as moon.<name>
  runtime/moon/*.lua    Lua runtime library (embedded; games can override any module)
  tools/docs.zig        API docs / LuaLS annotation generator
  web/shell.html        HTML page for web builds
examples/               sample games
tests/lua/              headless Lua tests and fixtures
docs/                   guides and generated references
```
