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
| `poll()` | `open` / `message` / `close` / `room` events since the last poll |
| `sim(conn or nil, {latency, jitter, loss})` | network simulation on incoming events |

Events wait in a per-VM inbox and are handed out at the start of a tick. Network input therefore
enters the simulation at a defined point. The connection is reliable and ordered. `loss` drops
only messages sent with `{ unreliable = true }`.

A peer that sends a message larger than 1 MB is disconnected. This keeps the server stable.

## Sync mode 1: authoritative

The room owns the world and clients mirror it. This works for any genre and any player count.

- **Snapshots.** Each synced field is packed and compared byte for byte with what that client
  last received. Only the changes are sent, so there are no dirty flags and Lua code can change
  tables freely.
  - Set the fields with the prefab's `sync = { "x", "y", "hp" }`. The default is position,
    animation, health and state.
  - Components declared with `sync = true` are added automatically.
  - Entities with `net = false` or `transient = true` stay on the server.
- **Interpolation.** Other entities are drawn about 100 ms behind (`interp`), blended between
  snapshots.
- **Prediction.** The client applies its own input immediately with the prefab's
  `apply_input(e, input, dt)`, the same function the server runs. When a snapshot arrives, the
  client takes the server's position and replays the inputs the server has not acknowledged yet.
  - Every input is applied exactly once on the server.
  - A tick with no input moves nothing.
  - A backlog of inputs drains two per tick.
- **Area of interest.** With room `aoi = 200`, a client receives only entities within that range
  of its own. Entities that leave the range are removed on the client and arrive in full when
  they come back. Use `net_always = true` for entities everyone must see.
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
  The server's systems do the game logic.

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
- **Seats.** The welcome message carries a seat token. If the connection drops, a session from
  `connect()` reconnects by itself after a second. The lobby recognizes the token and returns the
  player to the same seat and entity. Inputs that arrived before the drop still count.
- **Empty rooms.** An empty room closes after `linger` seconds (30 by default).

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

This produces a statically linked binary with no libc dependency. The glibc targets do not build,
because glibc's `<math.h>` rejects the renamed deterministic math functions. Use musl.

Put TLS in a reverse proxy (Caddy, nginx) in front of the server. Browsers on `https://` pages
must connect with `wss://`. The backend services guide covers deployment.

## Not covered

- UDP transport. WebSocket over TCP is the only transport. Use rollback when you need low latency.
- Cheat protection beyond the server's authority (input rate limits, replay verification of
  scores). The target is friends playing together. The protocol leaves room to add it later.
