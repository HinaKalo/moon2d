# Multiplayer

moon2d games go online with three pieces:

- `moon.net` — connections that carry Lua values.
- `moon.netplay` — client sessions, rooms, and two ways to keep worlds in sync.
- `moon2d serve` — the server: a lobby plus one Lua VM per room.

The same game folder is both the client and the server. Entity behaviour (`entities/*.lua`) is
shared, so the server runs exactly the code the client predicts with.

## Quick start

```
mygame/
  conf.lua              server = { port = 7777, room = "match", players = 4 }
  entities/player.lua   apply_input = function(e, input, dt) ... end   (shared movement)
  server/rooms/match.lua
  scenes/play.lua       the client
```

`moon2d gen room match` writes a commented room. A minimal authoritative room:

```lua
-- server/rooms/match.lua
return {
  mode = "authoritative",
  players = 4,
  level = "arena",                     -- optional: levels/arena.* loaded into room.world
  spawn_player = function(room, p)
    return room.world:spawn("player", { x = 40 * p.index, y = 80 })
  end,
  on_message = function(room, p, msg)  -- session:message(msg) from a client
    if msg.kind == "chat" then room:message(nil, { kind = "chat", from = p.name, text = msg.text }) end
  end,
}
```

The client scene:

```lua
-- scenes/play.lua
return {
  load = function(self)
    self.net = moon.netplay.connect("ws://127.0.0.1:7777/ws", { name = moon.prefs.get("name", "Ada") })
    self.net:join({ mode = "quick" })            -- or { mode = "create" } / { code = "ABCD" }
    self.net.on.joined = function(s, m) moon.hud.toast("room " .. (m.code or m.room)) end
  end,
  update = function(self, dt)
    moon.netplay.pump()
    self.net:send_input({ x = moon.input.axis("left", "right"), y = moon.input.axis("up", "down") })
    self.net:update(dt)
  end,
  draw = function(self) self.net.world:draw() end,
  ui = function(self) self.net:draw_stats() end,   -- ping, bandwidth, prediction
}
```

Run it:

```
moon2d serve mygame                       # lobby + rooms on port 7777
moon2d mygame                             # a client (run two)
moon2d serve mygame --bots 2              # plus two headless bot clients (your main.lua/scene logic)
moon2d mygame --net-sim 120ms,20ms,2%     # how it feels on a bad connection
```

## Transport: `moon.net`

| call | what |
|---|---|
| `connect(url)` | WebSocket client (`ws://`; the web build uses the browser's WebSocket, so `wss://` works there) |
| `listen(port)` | WebSocket server on `/ws` (desktop and server builds) |
| `loopback()` | two connected ends in this process: listen servers, single player through the same code, tests |
| `send(conn, value)` | any Lua value, encoded with `moon.pack` |
| `send_packed(conn, bytes)` | bytes that already are a `moon.pack` value: encode once, send to many |
| `poll()` | `open` / `message` / `close` / `room` / `returned` events since the last poll |
| `sim(conn or nil, {latency, jitter, loss})` | network simulation on incoming events |
| `configure(conn or nil, {max_message, max_queue, ping, timeout, compress})` | limits and keepalive of one connection, or the defaults |
| `stats(conn)` | message and wire byte counters, `idle` seconds |
| `pending(conn)` / `transport(conn)` / `owner(conn)` | send backlog, `ws` / `web` / `loopback`, the VM that receives its events |

Events wait in a per-VM inbox and are handed out at the start of a tick. Network input therefore
enters the simulation at a defined point. The connection is reliable and ordered. `loss` drops
only messages sent with `{ unreliable = true }`.

Each desktop WebSocket has its own writer thread, so `send` never waits for the network:

- **Slow peers.** A peer more than `max_queue` bytes behind (8 MB) is dropped instead of slowing
  its room down.
- **Message size.** A server's peers may send messages up to `max_message` (1 MB); bigger ones end
  the connection. Clients accept up to 64 MB from their server. Fragmented messages are joined.
- **Keepalive.** An idle connection sends a ping every 10 s and is closed after 30 s of silence.
- **Compression.** With `compress = true`, messages of 1 KB and more are deflated on the writer
  thread and inflated on the reader thread (a `0xC1` prefix; MessagePack never uses that byte).
  `moon.netplay` turns it on when both sides announce it in hello / welcome
  (`netplay.compress = false` keeps it off). `moon.pack.deflate` / `inflate` compress other data,
  such as saves.

## Sync mode 1: authoritative

The room owns the world and clients mirror it. This works for any genre and any player count.

- **Snapshots.** Every send (`send_every` ticks, 2 by default), `moon.replica` packs each synced
  field once, natively, and compares it byte for byte with the last frame. Each client gets the
  fields changed since what it last received, copied from those bytes, so the cost does not grow
  with fields times players. There are no dirty flags: Lua code can change tables freely.
  - Set the fields with the prefab's `sync = { "x", "y", "hp" }` (inherited through `extends`).
    The default is position, animation, health and state.
  - Components declared with `sync = true` are added automatically.
  - Only the entity's own fields travel (prefab defaults are copied into entities, methods do not
    travel). A field set to nil is sent as nil.
  - Entities with `net = false` or `transient = true` stay on the server.
- **Bandwidth.** Room `net_budget = 4000` limits the entity bytes of one snapshot. The player's own
  entity always goes first, then the entities that waited longest, weighted by `net_priority`
  (prefab or entity, default 1) and, with a radius area of interest, by closeness. The rest follow
  in the next snapshots.
- **Large worlds.** Room `net_sleep = true` (or a number of sends, 30 with `true`) re-reads
  entities that have not changed for that long only every `net_rescan` sends (4); entities that
  receive input are read every time. After changing a sleeping entity from code that should show
  at once, call `room.replica:touch(e.id)`.
- **Interpolation.** Other entities are drawn about 100 ms behind (`interp`), blended between
  snapshots.
- **Prediction.** The client applies its own input immediately with the prefab's
  `apply_input(e, input, dt)`, the same function the server runs. When a snapshot arrives, the
  client takes the server's position and replays the inputs the server has not acknowledged yet.
  - Every input is applied exactly once on the server.
  - A tick with no input moves nothing.
  - A backlog of inputs drains two per tick.
- **Area of interest.** With room `aoi = 200`, a client receives only entities within that range
  of its own entity; `aoi = { w = 640, h = 360, margin = 32 }` uses a rectangle around it, and
  `aoi = function(room, p, view)` sets `view:focus(x, y, r)` or `view:area(x0, y0, x1, y1)` itself.
  An entity stays until it is a margin (r / 8) past the edge, so it does not flicker at the border.
  Entities that leave arrive as `out` and vanish on the client (`on_vanish`, not `on_destroy`);
  destroyed ones arrive as `gone`. Both come back in full. Use `net_always = true` for entities
  everyone must see.
- **Lag compensation.** `room:rewind(p, fn)` moves the other entities back to where player `p`
  saw them, runs `fn`, and then restores them. Do hit checks for that player's shots inside `fn`.
- **Discrete actions.** Send discrete actions as messages (`session:message`), or as RPCs that a
  prefab declares:

  ```lua
  rpc = { use_item = function(e, room, p, args) ... end },   -- only the owner may call
  rpc_public = { open = true },                                -- ...unless listed here
  ```

  Clients call them with `session:rpc(entity, "use_item", { slot = 2 })`. The player entity from
  `spawn_player` is owned by that player.
- **Systems.** In a mirrored world, only systems marked `side = "client"` run, plus animation.
  The server's systems do the game logic. The room's world has `side = "server"`, so
  `side = "client"` systems never run there.
- **Lower level.** `moon.replica.new()` gives the encoder alone: `rep:frame()`, `rep:put(e, fields)`
  for each entity, `rep:finish()`, then one `rep:view()` per client and `view:snapshot(header)` for
  `moon.net.send_packed`. A view created with `{ acked = true }` keeps the frame the client
  acknowledged (`view:ack(seq)`) as its baseline and repeats changes until then, for unreliable
  transports.

## Sync mode 2: rollback

Rollback suits 2 to 4 player action and fighting games. Every client runs the whole simulation.
The room starts the match when it is full, relays inputs, and compares state hashes.

```lua
-- server/rooms/duel.lua
return { mode = "rollback", players = 2 }

-- client
session:use_rollback({
  delay = 2,                                       -- input delay in ticks
  setup = function(world, players, seed) ... end,  -- spawn the match
  step = function(world, inputs, dt) ... end,      -- one tick; inputs[index]
})
session:join({ mode = "quick" })
-- each tick: session:send_input(input); session:update(dt); draw session:rollback_world()
```

- **Prediction.** Missing remote inputs are predicted as that player's last known input. When
  the real input differs, the world is restored from a `world:snapshot()` and re-simulated.
- **Desync detection.** Every 60 confirmed ticks, each client hashes the state after that tick.
  The room answers `synced` when the hashes agree and `desync` when they do not. Listen with
  `session.on.desync`.
- **Cross-platform.** Desktop and web compute the same bits, so they can play the same match.
  The engine's math is deterministic: no FMA contraction, and software transcendentals. Use
  `moon.rng` or `math.random` (seeded) inside `step`, never wall-clock time.

## Lobby, seats and reconnects

`moon2d serve` runs the lobby in its main VM and each room in its own VM on its own thread.

- **Protocol and version check.** The client says hello with the protocol version and a schema
  hash covering components, sync flags and prefab names. On a mismatch the lobby refuses the
  client with "please update the game".
- **Quick match.** Fills the oldest open public room of the kind, or opens a new one.
- **Private rooms.** `{ mode = "create" }` opens a private room with a 4-letter code that friends
  join with `{ code = "ABCD" }`.
- **Seats.** A seat is `online`, `away` or released. When a connection drops, the seat and its
  entity are held for `seat_grace` seconds: 60 by default, 30 in persistent rooms, and until the
  room ends in rollback matches. The others get `away`, then `rejoined` or `left`. A held seat
  counts as taken, so the room can be full with someone away.
- **Coming back.** The welcome message carries a seat token. A session from `connect()`
  reconnects by itself after a second, and the lobby returns it to its seat and entity. Inputs
  that arrived before the drop still count.
- **Identity.** Sessions also send this install's device key (prefs `net.device`). The server
  keeps only a hash of it as the player's identity (`d:...`; `u:<id>` for a signed-in
  `moon.online` account, whose session is sent only to the server `moon.online` uses). A game
  restarted without its token gets its away seat back by identity. A connection still holding a
  seat is replaced (it gets `kicked` with `replaced`) when the same token joins, or the same
  identity while that connection has gone quiet. A second window of the same install gets its own
  seat. Pass `connect(url, { device = false })` or a string to change this.
- **Leaving.** `session:close()` sends `bye`: the seat is freed at once. `def.on_release(room, p,
  reason)` runs before the entity is removed (return true to keep it).
- **Room errors.** When a room fails, its players return to the lobby, get `room_lost`, and ask
  for a room again by themselves.
- **Empty rooms.** An empty room with no held seats closes after `linger` seconds (30 by default).

## Persistent worlds

A room with `persist = true` (or a table of options) keeps its world on disk:

```lua
-- server/rooms/world.lua
return {
  mode = "authoritative", players = 16,
  persist = { autosave = 60, save_on_empty = true, pause_when_empty = true, keep_records = true },
  on_new_world = function(room, seed) ... end,   -- generate a world that has no save yet
  spawn_player = function(room, p) ... end,      -- a player with no record
}
```

```
moon2d serve mygame --world main [--new-world] [--seed 42]
```

- **The save.** `worlds/<name>/room.sav` holds the world, `room.state`, the player records,
  metadata and a content hash. It is written atomically and checksummed, the previous version is
  kept as `.bak`, and a hash mismatch on load stops the room instead of running a damaged world.
  Autosaves run on a background thread (`moon.fs.write_save_async`); the save on exit is written at
  once, also when the server is stopped with Ctrl+C or SIGTERM.
- **Records.** A player's character is not part of the saved world. When their seat is released,
  the entity is stashed in the record of their identity (`world:stash(e)`, which runs `on_vanish`
  instead of `on_destroy`). When that identity joins again, the entity comes back
  (`world:unstash`, then `def.on_restore(room, p, e, record)`). Players online at a save travel in
  their records too.
- **Empty worlds.** With `pause_when_empty` the world does not run while nobody is online.
  Persistent rooms do not close when empty.
- **Errors.** A room error keeps the last good save and writes `worlds/<name>/crash-<time>.log`.
  The lobby restarts the world after 1 s, doubling the wait up to 30 s while it keeps failing.
  Players who ask meanwhile join as soon as it is back.
- **Operators.** `server/overrides.lua` returns `{ [kind] = { field = value }, ["*"] = {...} }`,
  or `function(def, kind, args)`, merged into room definitions (player counts, save intervals...)
  without changing the game's files.
- **Tests.** `--test-kill-after-saves N` and `--test-kill-mid-save` exit with code 137 around a
  world save, as a kill would. `tests/net_persist` uses them.

Optional `server/main.lua` adds lobby hooks:

```lua
return { on_hello = function(peer) end, on_message = function(peer, msg) end, on_tick = function(dt) end }
```

Listen server (a player hosts, no separate process): create a room in the client with
`moon.netplay.host(def)`, connect the host player through `moon.net.loopback()`, and call
`host:accept(conn)` for each connection.

## Testing

- `tests/lua/net_test.lua` runs in-process with loopback and simulated latency. It covers ordering,
  prediction convergence, rollback hash agreement, area of interest, rewind and RPC permissions.
- `moon2d serve tests/net_game --bots 2 --net-sim 60,20,0` uses real sockets. Two bot processes
  join a room, one drops and reconnects, and both check that their prediction matches the server
  exactly.
- `moon2d serve tests/net_rollback --bots 2` runs rollback over real sockets and requires six
  agreeing hash checks.
- `tests/net_persist` kills a persistent world server after a save and in the middle of one, makes
  its room fail once, and checks that every restart loads the last complete save.
- Bots are the game itself, run with `--headless --realtime -- <port> bot<i>`. Make your
  main.lua or a scene act as a bot when it sees those arguments.

Desktop and web can play together. The web build connects through the browser's WebSocket.
Under Node, the web bot needs Node 22 or newer, because older versions have no global `WebSocket`.

## Hosting

`zig build server` builds `moon2d-server`, the same engine with no raylib linked: every graphics
and audio call is a no-op. It runs `serve`, the tools and bots.

For a Linux host:

```
zig build server -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe -p out/linux
```

This produces a statically linked binary with no libc dependency. The glibc targets
(`x86_64-linux-gnu`, `aarch64-linux-gnu`) build too.

Put TLS in a reverse proxy (Caddy, nginx) in front of the server. Browsers on `https://` pages
must connect with `wss://`. The backend services guide covers deployment.

## Not covered

- UDP transport. WebSocket over TCP is the only transport. Use rollback when you need low latency.
- Cheat protection beyond the server's authority (input rate limits, replay verification of
  scores). The target is friends playing together. The protocol leaves room to add it later.
