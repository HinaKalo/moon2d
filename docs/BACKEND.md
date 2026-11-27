# Backend services

`moon2d serve <game>` hosts multiplayer rooms (see [NETWORKING.md](NETWORKING.md)) and an HTTP
API on the same port. The API has built-in services, game-defined routes and static files. The
lobby VM handles the HTTP side. Data lives in SQLite (`moon.db`) in the server's save directory.

Games call the services with `moon.online`. It works the same in desktop and web builds.

## Turning it on

Nothing to do. Every service is on by default. Configure them in `conf.lua`:

```lua
server = {
  port = 7777,
  db = "server.db",                          -- in the save directory (--save-dir moves it)
  services = { "accounts", "saves", "leaderboards", "achievements", "config", "telemetry", "admin" },
  config = { motd = "Welcome!", double_xp = false },      -- remote config defaults
  leaderboards = { arcade = { order = "desc" }, speedrun = { order = "asc" } },  -- omit: any board, higher wins
  static = { ["/play/"] = "web/mygame", ["/updates/"] = "release/bin" },          -- files served natively
  save_limit = 256 * 1024,                   -- bytes per cloud save
  rate = { burst = 60, per_second = 20 },    -- per client address (X-Forwarded-For behind a proxy)
  cors = "*",
  admin_token = nil,                         -- default: generated into admin_token.txt (save dir)
  backend = true,                            -- false: rooms only, no HTTP API
},
online = { url = "https://game.example.com" },  -- where moon.online connects (client side)
```

## Built-in services

All bodies are JSON. Authenticated routes need `Authorization: Bearer <session token>`.

| service | routes |
|---|---|
| accounts | `POST /api/auth/guest {device}`, `POST /api/auth/register {name, password}` (a guest token turns that guest into the named account), `POST /api/auth/login`, `POST /api/auth/logout`, `GET/POST /api/me` |
| saves | `GET /api/saves`, `GET /api/saves/:slot`, `PUT /api/saves/:slot {data, base}` (409 with the server copy when `base` is stale), `DELETE /api/saves/:slot` |
| leaderboards | `POST /api/scores/:board {score, meta?, replay?}` (keeps your best), `GET /api/scores/:board?limit&offset` (+ `me`), `GET /api/scores/:board/:user/replay` |
| achievements | `GET /api/achievements`, `POST /api/achievements {id, progress?}` (goals from `data/achievements.lua` when present) |
| config | `GET /api/config`: defaults from conf, overridden by admin-set values, each optionally rolled out to a percentage of users |
| telemetry | `POST /api/events {events = [{name, data, t}]}` (up to 100 per call), `POST /api/crash {message, traceback, version, platform}` |
| admin | `/api/admin/stats`, `users`, `ban`, `config`, `crashes`, `events`, `rooms`, `scores/:board/:user` (DELETE). Needs the admin token |
| (always) | `GET /api/health` |

The services are built for friends' games and small communities:
- Passwords are stored as argon2id hashes.
- Session tokens are random, stored as SHA-256 hashes, and expire after 30 days.
- The rate limit counts per client address.
- Uploads have size limits.
- There is no anti-cheat: scores are taken as submitted. Replays attach to scores so friends can
  watch them. The server does not verify them.

## Game routes

`server/routes/*.lua` files return routes:

```lua
return {
  ["GET /api/hello/:name"] = function(req, res)
    return { hello = req.params.name }                  -- a table answers JSON
  end,
  ["POST /api/gift"] = { auth = true, limit = 5, handler = function(req, res)
    local db = require("moon.backend").db
    if not req.json or not req.json.to then return res:error(400, "to required") end
    db:exec("INSERT INTO gifts (from_id, to_id, at) VALUES (?, ?, ?)", { req.user.id, req.json.to, os.time() })
    return { ok = true }
  end },
}
```

- `req` has `method`, `path`, `params`, `query`, `headers` (lower-case), `body`, `json`, `remote`
  and `user` (when a valid session token was sent).
- `res` has `json(v, status)`, `text(s, status)`, `error(status, msg)`, `status(n)` and
  `header(k, v)`.
- `auth = true` answers 401 without a session.
- `admin = true` requires the admin token.
- `limit` is the cost against the rate limit, 1 by default.
- A handler that raises answers 500. The traceback goes to the server log.

**Migrations.** `server/migrations/*.sql` run once each, in name order, inside a transaction.
The `moon_migrations` table records which have run.

## `moon.db`

`moon.db` is SQLite with prepared statements. It works in desktop and server builds, not on the
web.

```lua
local db = moon.db.open("game.db")                   -- save directory; ":memory:" for scratch
db:exec("INSERT INTO t (a, b) VALUES (?, ?)", { 1, "x" })  --> changes, last_insert_rowid
db:exec("UPDATE t SET b = :b WHERE a = :a", { a = 1, b = "y" })
db:query("SELECT * FROM t WHERE a > ?", { 0 })      --> { {a = 1, b = "y"}, ... }
db:one(sql, params)  db:value(sql, params)
db:transaction(function() ... end)                    -- commits, or rolls back and re-raises
```

Databases open in WAL mode with foreign keys on and a 5 s busy timeout. Room VMs can open the
same file.

## The client: `moon.online`

```lua
local online = moon.online                     -- reads conf.online.url
online.login_guest(function(ok, err) end)      -- automatic before the first authenticated call
online.register("ada", "correct horse", cb)    -- the guest's progress moves to the account
online.login("ada", "correct horse", cb)

online.save("slot1", moon.pack.encode(state), function(ok, err, server_copy) end)
online.on_conflict = function(slot, mine, server) return "local" end   -- or "server", or nil
online.load("slot1", function(data, err, version) end)

online.submit_score("arcade", 4200, { meta = { level = 3 }, replay = rec_text })
online.scores("arcade", { limit = 10 }, function(board) -- board.entries, board.me
end)

online.unlock("first_win")                     -- online.on_unlock(id) when the server confirms
online.fetch_config(function(cfg) end); online.get("double_xp", false)
online.track("level_done", { level = 3 })      -- batched every 30 s
online.report_crash(message, traceback)
```

**Offline-first.**
- Saves, scores and achievements that cannot reach the server wait in a queue. The queue is
  kept in prefs, so it survives restarts, and is retried every few seconds.
- Events are batched.
- The remote config is cached for offline starts.
- Each cloud save remembers the server version it was based on, per account and slot. When
  another device has saved since, `on_conflict` chooses which copy wins.

## Desktop updates

1. `zig build release -Dgame=mygame -Drelease-version=7` writes
   `zig-out/release/mygame/bin/manifest.json`. You can also run `moon2d manifest <dir>
   --version 7`. The manifest lists every file's size and SHA-256.
2. Host that folder: `static = { ["/updates/"] = "path/to/bin" }`.
3. In the game:

   ```lua
   moon.online.check_update(function(info)
     if info and #info.files > 0 then
       moon.online.install_update(info, nil, function(ok, err)
         if ok then moon.updater.restart() end
       end)
     end
   end)
   ```

**How files are installed.**
- Each file is written to `name.part`, checked against its SHA-256, and renamed into place.
- The running executable is renamed to `.old` first, because Windows allows renaming a running
  file but not overwriting it. Call `moon.updater.cleanup()` at startup to remove leftovers.
- Paths in a manifest cannot leave the install directory: no `..`, no absolute paths, no drive
  letters.
- `--install-dir` points the updater at another folder, for tests or portable layouts.

## Admin

`moon2d admin <url> <command> --token T` calls the admin routes of a running server. The token
can also come from the `MOON_ADMIN_TOKEN` environment variable.

```
moon2d admin https://game.example.com stats
moon2d admin https://game.example.com users ada
moon2d admin https://game.example.com ban 42          (unban 42)
moon2d admin https://game.example.com config double_xp true 25     (25% of users)
moon2d admin https://game.example.com config double_xp --delete
moon2d admin https://game.example.com crashes 10
moon2d admin https://game.example.com events level_done
moon2d admin https://game.example.com rooms
moon2d admin https://game.example.com delete-score arcade 42
```

## Deploying

1. Build the server for the host:
   `zig build server -Dtarget=x86_64-linux-musl -Doptimize=ReleaseSafe -p deploy/out`. This
   gives a static binary with no raylib and no libc to install. On Windows hosts, use
   `zig build server`.
2. Copy the binary and the game folder to the machine. Run
   `moon2d-server serve game --save-dir data`. To run it as a service, adapt
   `deploy/moon2d.service`.
3. Put [Caddy](https://caddyserver.com) in front with `deploy/Caddyfile`. Caddy provides HTTPS
   certificates automatically and passes WebSockets through. Clients then use
   `wss://host/ws` and `https://host/api/...`.
4. For a container, build with `deploy/Dockerfile`: the server, your game, and a `/data` volume
   for the database.
5. Back up the save directory, which holds `server.db` and its `-wal` file. With the server
   running, use `sqlite3 server.db ".backup backup.db"`.

The web build can be served by the game server itself
(`static = { ["/"] = "web/mygame" }`: longer prefixes win, and paths with no file there fall through to the API routes) or by any static host.
