# Tools

Everything is one executable, `moon2d`. Run it with a game folder to play, with a subcommand for a
tool, or with flags for automation.

## While the game runs

| key | what it does |
|---|---|
| F1 | stats: fps, tick time, entities, draw calls, memory |
| F2 | editor: pause, step, time scale; pick an entity and edit its fields; drag, spawn prefabs at the cursor, undo/redo; write the level or a data table back to its file |
| F3 | collision shapes (and hit boxes in the action template) |
| F4 | profiler: Lua and native spans, per-system times. Shift+F4 exports a chrome://tracing file |
| \` | Lua console |
| F5 / save a file | hot reload. Lua, data, maps and assets reload; the world keeps its state |

## Subcommands

| command | what it does |
|---|---|
| `moon2d new <dir> [template]` | a new game from one of the ten templates (CONVENTIONS.md) |
| `moon2d gen <kind> <name> [--game dir]` | a commented skeleton: `scene`, `entity`, `system`, `ui`, `data`, `level`, `room`, `route` |
| `moon2d check <game>` | data schemas and references, prefabs, scenes, levels, asset references, translation coverage. Exits 1 on errors |
| `moon2d test <game>` | the game's `tests/*.lua` (moon.test) and every `tests/replays/*.rec` replayed with hash checks |
| `moon2d locale <game> export\|import [csv]` | every translation (including keys used in code) as one CSV, and back |
| `moon2d assets search <words>` / `add <id...>` | the moon asset library. Files are checked by sha256; animation strips get an animation spec; credits are recorded |
| `moon2d serve <game> [--port 7777]` | the game's server: rooms, HTTP routes, services (NETWORKING.md, BACKEND.md) |
| `moon2d serve <game> --bots N` | ...plus N headless copies of the game as clients (`-- <port> bot<i>`); exits when they do |
| `moon2d admin <url> <command>` | a running server's admin routes |
| `moon2d manifest <dir> [--version v]` | `manifest.json` with every file's sha256, for desktop updates |

## Flags

| flag | what it does |
|---|---|
| `--headless` | no window or audio (tests, CI, bots) |
| `--frames N`, `--screenshot out.png` | stop after N frames, capturing the last one |
| `--realtime` | headless but at wall-clock pace (network bots) |
| `--record f.rec` / `--replay f.rec` | deterministic input recording and playback with state hashes every 60 ticks; HTTP responses are recorded too |
| `--mount dir` | an extra folder over the game (test drivers, mods); bots get it too |
| `--save-dir dir` | the save folder (tests) |
| `--net-sim 120ms,20ms,2%` | latency, jitter and loss on every connection |
| `--install-dir dir` | where moon.updater installs |
| `--test dir` | run `moon.test` files headless |
| `-- args...` | arguments for the game (`moon.sys.args()`). The name of a scene skips the title |

## Building and shipping

| command | result |
|---|---|
| `zig build` | `zig-out/bin/moon2d.exe` |
| `zig build test` | everything: unit tests, Lua tests, the determinism fixture, the app/kit/editor drivers, all templates, the examples' drivers, multiplayer bots over real sockets, the backend bot |
| `zig build docs` | `docs/API.md` and `docs/moon.d.lua` (editor completion via LuaLS) |
| `zig build pack -Dgame=<dir>` | one executable with the game inside |
| `zig build web -Dtarget=wasm32-emscripten -Dgame=<dir>` | `zig-out/web/<game>/` |
| `zig build web-smoke ...` | the web build run headless under Node |
| `zig build release -Dgame=<dir> [-Drelease-version=N]` | `zig-out/release/<game>/`: `bin/` (packed exe and `manifest.json`), `web/`, `server/` |
| `zig build server [-Dtarget=x86_64-linux-musl]` | `moon2d-server`: no raylib, for hosting |

## Tests for your game

- `tests/*.lua` with `moon.test` (`describe` / `it` / `expect`). The game's files are mounted, so
  `require("rules")` works.
- `tests/replays/*.rec` come from playing with `--record`. Commit them; `moon2d test` replays
  them and fails on any divergence.
- For end-to-end runs, write a driver folder with a `main.lua` (`moon.conf.app = true`) that
  plays your scenes from a coroutine. Run it with
  `--mount driver --headless --frames N`. `tests/lantern_driver` is an example.
- For online games, give the game a bot mode (it reads `moon.sys.args()`) and run
  `moon2d serve . --bots 2`. `examples/arena/main.lua` is an example.
