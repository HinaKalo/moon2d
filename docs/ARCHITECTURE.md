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
3. N fixed ticks: `input.tickBegin` (sample devices or replay) → background job results (HTTP...)
   handed to Lua in request order (`src/core/jobs.zig`) → `moon._tick(dt)`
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

## Large worlds

`src/modules/space.zig` indexes entity tables by id in a bucket grid and in chunks. Each tick of a
chunked world:

1. `space:sync` re-reads positions.
2. `space:step` decides who is awake: within `radius` chunks of an anchor entity or point. It
   fills reusable Lua arrays with the awake, woken and sleeping entities, in id order.
3. `world.lua` runs the transitions, then iterates only the awake list.

`src/modules/props.zig` keeps static objects as fixed-size records in chunk buckets:

- a free list with generation-checked ids;
- a binary heap of due ticks;
- physics bodies registered only for the active chunks (`activate`, driven by
  `space:signature()`).

Drawing collects the visible props sorted by (y, id). `World:draw` calls `draw_until(y)` before
each world-layer entity, so props and entities interleave without a Lua table per prop.

`src/modules/terrain.zig` stores u16 cells per layer and caches a quad list per chunk. It rebuilds
the list (base variant by a position hash, then the edge and corner overlays of higher-priority
neighbours) only when the chunk or a neighbouring cell changes. `set` writes through to the
physics tile grid (`WorldData.setCell`) and to the path grid's costs.

`src/modules/gen.zig` uses only an integer PRNG, Perlin noise and arithmetic (no trigonometry), so
generated worlds are bit-identical everywhere. Props and terrain save as explicit little-endian
bytes. Their hashes are part of `world:hash()`.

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

A simulation must compute the same bits on every run and on every target (desktop and wasm): replays,
lockstep/rollback multiplayer and server re-simulation depend on it.

- fixed ticks (`tick_rate`), interpolated drawing (`alpha`)
- `moon.seed` seeds `math.random`, `moon.rng` default stream, camera shake, particle emitters
- `moon.rng.new(seed)` gives independent streams whose state can be saved
- transcendental math is ours, not the C library's: `src/core/detmath.zig` (musl's sin/cos/tan/exp/
  log/log2/log10 as ported in Zig's compiler_rt, Go's pow). The Lua sources are compiled with
  `-Dsin=moon_sin` etc. and `-ffp-contract=off` (no FMA on desktop that wasm would not do), and
  `math.log` is replaced so Windows (Lua's C89 mode) and the web take the same path
- Lua's string-hash seed is fixed (`luai_makeseed`), so `pairs()` over string keys visits them in the
  same order on every run; iterating tables keyed by tables/functions still depends on addresses
- background jobs complete inline in deterministic runs (`--record`, `--replay`, `--frames`, headless),
  so their results arrive at the tick after the request
- `--record`/`--replay` store per-tick action states, mouse data and raw key/pad presses, and async
  results (`event http <seq> <moon.pack bytes>`), so a replay never touches the network; if the game
  defines `moon.hash()`, its value is stored every 60 ticks and checked on replay
- `tests/determinism` hashes math, easing, random streams, physics and path finding; `zig build test`
  runs it, and the same hash must come out of `zig build web-smoke -Dgame=tests/determinism`

## Background jobs and threads

`src/core/jobs.zig` runs work that must not stall a frame (HTTP requests; asset decoding) on worker
threads and delivers the results at the start of a tick, sorted by request number. On the web, jobs run
inline or are completed from JavaScript (`src/web/moon_lib.js`: fetch). Per-VM engine state
(`engine.L`, the tick clock, error buffers, the default random stream, `moon.pack` buffers) is
thread-local, and the shared parts (log ring, file watching, the string arena) are locked, so several
Lua VMs can run on several threads (server rooms); `src/lua/vm_threads_test.zig` checks that 64 VMs on
8 threads compute what one VM computes.

## Networking and the server

`src/modules/net.zig` is the transport:
- Desktop WebSocket clients have their own handshake and framing over `std.Io.net`, with one
  thread per connection.
- Server peers use `std.http.Server` on threads started by an accept thread.
- On the web, the browser's WebSocket is used (`moon_lib.js`).
- Loopback connections live entirely in memory.

Every Lua VM has an inbox:
- Threads push events into it with the time they should be delivered (network simulation).
- `moon.net.poll()` takes the due events at the start of a tick.
- Only the owning VM sends on a connection, and it frees closed connections.

`moon2d serve` (`app.zig`) ticks the main VM in real time:
- `moon.server` (Lua) runs the lobby there.
- `net.room_start` runs `runRoom` on a new thread: a fresh VM that boots with `moon._room` set and
  hosts `server/rooms/<kind>.lua` through `moon.netplay`.
- Moving a peer to a room means changing the owner of its connection.

Plain HTTP on the same port works like this:
- The request is copied into an `http` event for the main VM, where `moon.backend` routes it.
- The peer thread waits for `moon.net.respond`.
- Static mounts are served natively, without Lua.

`zig build server` compiles the same `main.zig` without the raylib C library:
- `src/server/raylib_stub.zig` is generated from raylib-zig's extern declarations by
  `src/server/gen_raylib_stub.py`.
- It exports every raylib function as a no-op that returns zeroes.
- Headless code paths never notice.

## The app layer

`src/runtime/moon/boot.lua` loads conf.lua into `moon.conf`, then requires main.lua if there is one;
without main.lua (or with `conf.app = true`) it calls `moon.app.boot()`, which reads the folders
(entities, systems, components, data, locale, theme), indexes assets/, binds the default controls,
applies saved settings and opens the title screen. Each scene visit is an instance of its
definition wrapped in a `moon.scene` entry, so the scene stack, transitions and pausing are the
existing ones. Scenes draw the world in the canvas; `ui(self)` of every visible scene, and HUD
messages, are drawn in the overlay between `gfx.ui_begin()` and `gfx.ui_end()`: canvas coordinates,
window resolution, above the canvas and its hi-res text. Before a hot reload, `app.persist()` puts
the gameplay scene and its world into `moon.state`, and the next boot enters it again.

## Tools

- `src/core/aseprite.zig` decodes .aseprite files (layers composited, linked cels, tags, slices);
  `gfx.aseprite` builds the sheet texture and moon.assets turns tags into animations.
- `moon.editor` (F2) and `moon.prof` (F4) are Lua modules loaded by the debug overlay; the editor
  pauses worlds through moon.app and writes files with `moon.fs.write_game` (desktop, unpacked).
- `moon2d check|locale` start the game headless with `run_opts.tool`; boot.lua then runs
  `moon.tools` instead of the game. `moon2d test` runs the game's tests and each
  tests/replays/*.rec in child processes. Recordings keep the game arguments (`args` line).
- `src/tools/assets_cli.zig` talks to the moon asset library: `/api/catalog` (cached a day) and
  `/download/<id>.zip`.
- Mods are sub-folders of `mods/`, mounted over the game by boot.lua (`moon.fs.mount`) before the
  game's folders are read.
- `zig build release` runs `zig build pack` (GUI, ReleaseFast) and `zig build web` into
  zig-out/release/<game>/.

## Plain data (`moon.pack`)

`moon.pack` encodes Lua values as deterministic MessagePack (sorted map keys, floats kept apart from
integers), so equal data gives equal bytes: comparing encodings is a change test, and `hash` is stable
across runs and targets. `copy`, `equal`, `diff` and `patch` work on the same plain-data model; saves,
network snapshots/deltas, rollback and undo build on them.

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
