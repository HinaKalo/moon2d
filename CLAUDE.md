# moon2d — notes for working on this repository

Pure-code 2D game framework: Zig 0.17.1 runtime + raylib (raylib-zig 6.2) + embedded Lua 5.4 (compiled
from source, hand-written C API decls in `src/lua/c.zig`). See README.md and docs/ARCHITECTURE.md.

## Commands

- `zig build` / `zig build test` (Zig unit tests + `moon2d --headless --test tests/lua`) / `zig build docs`
- Run a game: `zig-out/bin/moon2d.exe examples/<name> [--frames N --screenshot out/x.png] [-- game args]`
- Scripted playtest: write a `.rec` file (text: `MOONREC1 <seed> <ticks>`, `actions a b c`, one line per tick
  `<bits hex> <mx> <my> <mouse> <v1..vn>`) and run with `--replay`; `--record` at the same time stores state
  hashes, replaying that file must report "no divergence".
- Web: `zig build web|web-smoke -Dtarget=wasm32-emscripten -Dgame=examples/<name>`; emsdk 4.0.9 lives in
  `zig-pkg/N-V-__8AAJl1DwBezhYo_VE6f53mPVm00R-Fk28NPW7P14EQ`.

## Conventions

- Every native Lua function needs a `lua_docs` entry (enforced by a test); regenerate docs after API changes.
- Lua-facing cell/grid coordinates are 0-based (path, physics tiles, moon.grid); colors are 0xRRGGBBAA.
- Native module functions must not shadow method names of their userdata types (Zig rejects it).
- Option-table fields of stack types (`bind.Table`/`Index`/`Any`/`Function`) stay on the stack during the call.
- Python one-off edit scripts: put them in a file (bash heredocs mangle backslashes).
- Gameplay randomness should come from `moon.rng` streams or `math.random` (seeded by `moon.seed`) so replays stay deterministic.
