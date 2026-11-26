# Architecture

## Layers

```
 game (Lua)                main.lua, scenes, entities, data files
 ─────────────────────────────────────────────────────────────────────────────
 runtime (Lua, embedded)   src/runtime/moon/*.lua — boot loop, scene, tween, ui, dialogue, …
 native modules (Zig)      src/modules/*.zig — gfx, input, audio, physics, tilemap, path, fx, …
 core (Zig)                src/core — app loop, engine context, VFS, log, web glue
 bindings (Zig)            src/lua — Lua C API declarations, comptime binding generator, VM
 platform                  raylib (window, GL, audio, input), Lua 5.4 (compiled from source)
```

Rule of thumb: work that is per-pixel, per-tile, per-particle, per-body or per-path-node is native;
everything that decides *what the game is* lives in Lua where it can be read and replaced.

## A frame

`src/core/app.zig` (`frameStep`):

1. poll changed files (hot reload) → reload Lua or the changed asset
2. `input.frameBegin` — latch presses that happened since the last frame
3. N fixed ticks: `input.tickBegin` (sample devices or replay) → `moon._tick(dt)`
4. `moon._frame(dt)`
5. `gfx.beginFrame` (bind the virtual canvas) → `moon._draw(alpha)` → `gfx.endFrame` (post chain,
   present scaled to the window, then text queued under `hires_text`) → `moon._overlay()` in window space
6. audio/music streaming, screenshot/frame-limit/replay bookkeeping

`moon._tick`, `_draw`, `_overlay` are defined in `src/runtime/moon/boot.lua`; they advance loaded runtime
modules (timer, tween, cutscene, scene) and call the game's callbacks.

## Bindings

`src/lua/bind.zig` turns ordinary Zig functions into Lua functions at compile time:

```zig
pub const lua_api = .{ .move = move };
pub const lua_docs = .{ .move = .{ "id: integer, dx: number, dy: number", "number, number", "Move a body." } };

fn move(self: *World, id: i64, dx: f32, dy: f32) !struct { f32, f32 } { ... }
```

- parameters: numbers (floats floor into ints), strings, bools, optionals (`?T` = nil allowed), enums
  (Lua strings), `Color` (hex int / "#hex" / name / table), `Vec2`, `Rect`, plain structs (read from an
  options table field by field, defaults kept), userdata pointers (`*Image`), stack markers (`Table`,
  `Function`, `Any`, `Index`, `Rest`) and `*c.State` for manual stack work
- results: void, scalars, strings, optionals, tuples (multiple results), structs (tables), userdata
  values, `Pushed` (already pushed N values), error unions (`bind.fail("…", .{})` → Lua error with the
  function name)
- userdata types declare `lua_meta`, `lua_methods`, `lua_docs`, and optionally `luaGc`, `luaIndex`,
  `luaToString`…

A test in `src/modules/index.zig` fails the build if a function has no `lua_docs` entry (or a doc has
no function); `zig build docs` turns the same declarations into `docs/moon.d.lua` and `docs/API.md`.

## Adding a native module

1. `src/modules/thing.zig` with `lua_name`, `lua_api`, `lua_docs` (and `lua_types` for userdata).
2. Add it to `all` in `src/modules/index.zig` (and to `lifecycle` in `hooks.zig` if it needs
   `afterWindow`/`afterFrame`/`onFileChanged`/`onLuaReload`/`shutdown`).
3. Add tests (Zig `test` blocks + `tests/lua/*.lua`) and run `zig build test docs`.

## Adding a runtime module

Drop `src/runtime/moon/thing.lua` (return a table) and add it to `src/runtime/index.zig`. It is
available as `moon.thing` (lazy) or `require("moon.thing")`. Games override a runtime module by
shipping `moon/thing.lua` themselves — game files are searched first.

## Files and saves

`src/core/vfs.zig`: ordered mounts (directories, `.pak` archives, a pak appended to the executable);
later mounts override earlier ones (mods). Saves are written atomically (`.tmp` → rename, previous
file kept as `.bak`) with a CRC32 header; reading falls back to the backup when the main file is
corrupt. On the web, `/save` is an IndexedDB-backed filesystem synced after each write.

## Text

`src/modules/font.zig` keeps a TTF's bytes and one glyph atlas per pixel size it is drawn at. A glyph is
rasterized the first time it is drawn at a size and shelf-packed into that size's texture (which grows
when full), so text is drawn 1:1 at any size and a new character costs one glyph upload, never an
atlas rebuild. With `conf.hires_text`, `print` calls aimed at the main canvas are queued with the
canvas-space position (gfx mirrors the transform stack) and drawn after the canvas is scaled to the
window, at the window's pixel size. They are therefore always above the canvas: a panel drawn later in
the frame does not cover them.

The canvas and post passes are copied without blending: the canvas alpha channel only records
blending and would otherwise darken translucent areas against the clear color.

## Determinism

- fixed ticks (`tick_rate`), interpolated drawing (`alpha`)
- `moon.seed` seeds `math.random`, `moon.rng` default stream, camera shake, particle emitters
- `moon.rng.new(seed)` gives independent streams whose state can be saved
- `--record`/`--replay` store per-tick action states, mouse data and raw key/pad presses; if the game
  defines `moon.hash()`, its value is stored every 60 ticks and checked on replay

## Web

`zig build web` compiles Zig, Lua and raylib for `wasm32-emscripten` (Lua's setjmp/longjmp lowered with
`-enable-emscripten-sjlj`), preloads the game folder as `/game`, and drives the frame from
`emscripten_set_main_loop`. Shaders written in the `effect()` dialect compile to GLSL 330 on desktop
and GLSL 100 on WebGL. `zig build web-smoke` runs a build headless under Node for CI.

## Zig 0.17 notes (for contributors)

- `std.Io` everywhere for files (`Dir.readFileAlloc(io, path, gpa, .unlimited)`), `main(init: std.process.Init)`.
- Type info: `@typeInfo(T).@"struct".field_names` / `field_types`, `fn` `.param_types`.
- `std.fmt.bufPrintSentinel`, `allocator.dupeSentinel` (wrapped as `util.bufPrintZ` / `util.dupeZ`).
- No `**` array repetition: use `@splat`.
- Build: `run.addPassthruArgs()`, `b.graph.path(.install_prefix, …)`.
