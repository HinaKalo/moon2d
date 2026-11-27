-- moon.backend — HTTP routes and built-in services of `moon2d serve` (the lobby VM runs them).
--
-- Routes: server/routes/*.lua return a table of "METHOD /path/:param" = function(req, res).
--   return {
--     ["GET /hello/:name"] = function(req, res) return { hi = req.params.name } end,   -- table -> JSON
--     ["POST /scores"] = { auth = true, handler = function(req, res) ... req.user.id ... end },
--   }
-- req: method, path, params, query (table), headers, body, json (decoded body or nil), remote, user
-- res: res:json(value, status), res:text(s, status), res:status(n), res:header(k, v),
--      res:error(status, message). Returning a table answers JSON, a string answers text.
--
-- Services (conf.lua server.services, default all): accounts, saves, leaderboards, achievements,
-- config, telemetry, admin. Their tables live in the SQLite database `server.db` (save directory;
-- conf server.db changes it). server/migrations/*.sql run once each, in name order.
-- Admin routes need `Authorization: Bearer <admin token>`: conf server.admin_token, or the token
-- written to admin_token.txt in the save directory on first start.

local M = { routes = {}, services = {}, limits = {} }

local json = moon.json

local function conf() return (moon.conf and moon.conf.server) or {} end

local function now_s() return os.time and os.time() or math.floor(moon.net.now()) end

-- ------------------------------------------------------------------ routing

local function compile(pattern)
  local method, path = pattern:match("^(%u+)%s+(/%S*)$")
  if not method then error("backend: route '" .. pattern .. "' must look like 'GET /path/:param'", 0) end
  local names = {}
  local lua_pat = "^" .. path:gsub("[%-%.%+%[%]%(%)%$%^%%%?%*]", "%%%0"):gsub("/:([%w_]+)", function(n)
    names[#names + 1] = n
    return "/([^/]+)"
  end) .. "/?$"
  return { method = method, path = path, pattern = lua_pat, names = names }
end

---Add a route: M.route("GET /path/:id", fn) or M.route("POST /x", { auth = true, handler = fn }).
function M.route(pattern, def)
  if type(def) == "function" then def = { handler = def } end
  local r = compile(pattern)
  r.handler, r.auth, r.admin, r.limit = def.handler, def.auth, def.admin, def.limit
  r.name = pattern
  M.routes[#M.routes + 1] = r
  return r
end

local function url_decode(s)
  s = s:gsub("+", " ")
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

local function parse_query(q)
  local t = {}
  for pair in q:gmatch("[^&]+") do
    local k, v = pair:match("^([^=]*)=?(.*)$")
    if k and k ~= "" then t[url_decode(k)] = url_decode(v) end
  end
  return t
end
M.parse_query = parse_query

local Res = {}
Res.__index = Res

function Res:status(n) self._status = n; return self end
function Res:header(k, v) self._headers[k] = v; return self end
function Res:json(v, status)
  self._status = status or self._status
  self._headers["content-type"] = "application/json"
  self._body = json.encode(v)
  self._sent = true
  return self
end
function Res:text(s, status)
  self._status = status or self._status
  self._headers["content-type"] = self._headers["content-type"] or "text/plain; charset=utf-8"
  self._body = tostring(s)
  self._sent = true
  return self
end
function Res:error(status, message) return self:json({ error = message or "error" }, status) end

local function cors(headers)
  headers["access-control-allow-origin"] = conf().cors or "*"
  headers["access-control-allow-headers"] = "authorization, content-type, if-match"
  headers["access-control-allow-methods"] = "GET, POST, PUT, DELETE, OPTIONS"
  headers["access-control-expose-headers"] = "etag"
end

-- token bucket per client address (X-Forwarded-For when behind a proxy)
local function allow(key, cost)
  local c = conf().rate or {}
  local burst, per_s = c.burst or 60, c.per_second or 20
  local t = moon.net.now()
  local b = M.limits[key]
  if not b then
    b = { tokens = burst, t = t }
    M.limits[key] = b
  end
  b.tokens = math.min(burst, b.tokens + (t - b.t) * per_s)
  b.t = t
  if b.tokens < cost then return false end
  b.tokens = b.tokens - cost
  return true
end

---Answer one 'http' event from moon.net (moon.server calls this).
function M.handle(ev)
  local raw = ev.data
  local res = setmetatable({ _status = 200, _headers = {}, _body = "" }, Res)
  cors(res._headers)
  local function finish()
    moon.net.respond(ev.conn, res._status, res._body, res._headers)
  end
  if raw.method == "OPTIONS" then
    res._status = 204
    return finish()
  end
  local client = (raw.headers["x-forwarded-for"] or raw.remote or ""):match("^[^,%s]*")
  local route, caps
  for _, r in ipairs(M.routes) do
    if r.method == raw.method or (r.method == "GET" and raw.method == "HEAD") then
      caps = { raw.path:match(r.pattern) }
      if caps[1] ~= nil then
        route = r
        break
      end
    end
  end
  if not route then
    res:error(404, "no route " .. raw.method .. " " .. raw.path)
    return finish()
  end
  if not allow(client, route.limit or 1) then
    res:error(429, "too many requests")
    return finish()
  end
  local req = {
    method = raw.method, path = raw.path, headers = raw.headers, body = raw.body, remote = client,
    query = parse_query(raw.query or ""), params = {},
  }
  for i, n in ipairs(route.names) do req.params[n] = caps[i] and url_decode(caps[i]) end
  if raw.body ~= "" and (raw.headers["content-type"] or ""):find("json", 1, true) then
    local ok, v = pcall(json.decode, raw.body)
    if not ok then
      res:error(400, "invalid JSON")
      return finish()
    end
    req.json = v
  end
  local auth = raw.headers["authorization"] or ""
  local bearer = auth:match("^[Bb]earer%s+(%S+)$")
  if route.admin then
    if not bearer or not moon.crypto.equal(bearer, M.admin_token or "") then
      res:error(401, "admin token required")
      return finish()
    end
  elseif bearer and M.services.accounts then
    req.user = M.user_for_token(bearer)
  end
  if route.auth and not req.user then
    res:error(401, "login required")
    return finish()
  end
  local ok, out = xpcall(route.handler, debug.traceback, req, res)
  if not ok then
    moon.sys.log("error", "route " .. route.name .. ": " .. tostring(out))
    res = setmetatable({ _status = 500, _headers = res._headers, _body = "" }, Res)
    res:error(500, "internal error")
  elseif not res._sent and out ~= nil then
    if type(out) == "table" then res:json(out) else res:text(tostring(out)) end
  end
  finish()
end

-- ------------------------------------------------------------------ database and migrations

local builtin_schema = {
  accounts = [[
    CREATE TABLE IF NOT EXISTS users (
      id INTEGER PRIMARY KEY, name TEXT UNIQUE, display TEXT, password TEXT, device TEXT UNIQUE,
      guest INTEGER NOT NULL DEFAULT 1, banned INTEGER NOT NULL DEFAULT 0, created INTEGER NOT NULL);
    CREATE TABLE IF NOT EXISTS sessions (
      token_hash TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      created INTEGER NOT NULL, expires INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id);
  ]],
  saves = [[
    CREATE TABLE IF NOT EXISTS saves (
      user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, slot TEXT NOT NULL,
      version INTEGER NOT NULL, data TEXT NOT NULL, updated INTEGER NOT NULL, PRIMARY KEY (user_id, slot));
  ]],
  leaderboards = [[
    CREATE TABLE IF NOT EXISTS scores (
      board TEXT NOT NULL, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
      score REAL NOT NULL, meta TEXT, replay TEXT, updated INTEGER NOT NULL, PRIMARY KEY (board, user_id));
    CREATE INDEX IF NOT EXISTS scores_rank ON scores (board, score);
  ]],
  achievements = [[
    CREATE TABLE IF NOT EXISTS achievements (
      user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE, id TEXT NOT NULL,
      progress REAL NOT NULL DEFAULT 0, unlocked INTEGER, PRIMARY KEY (user_id, id));
  ]],
  config = [[
    CREATE TABLE IF NOT EXISTS config (key TEXT PRIMARY KEY, value TEXT NOT NULL, rollout INTEGER NOT NULL DEFAULT 100);
  ]],
  telemetry = [[
    CREATE TABLE IF NOT EXISTS events (id INTEGER PRIMARY KEY, user_id INTEGER, name TEXT NOT NULL, data TEXT, at INTEGER NOT NULL);
    CREATE INDEX IF NOT EXISTS events_name ON events (name, at);
    CREATE TABLE IF NOT EXISTS crashes (id INTEGER PRIMARY KEY, user_id INTEGER, message TEXT, traceback TEXT,
      version TEXT, platform TEXT, at INTEGER NOT NULL);
  ]],
}

---Open the database, create the built-in services' tables, run server/migrations/*.sql.
function M.open_db(path)
  M.db = moon.db.open(path or conf().db or "server.db")
  local db = M.db
  db:exec("CREATE TABLE IF NOT EXISTS moon_migrations (name TEXT PRIMARY KEY, at INTEGER NOT NULL)")
  for _, name in ipairs({ "accounts", "saves", "leaderboards", "achievements", "config", "telemetry" }) do
    if M.services[name] then db:exec(builtin_schema[name]) end
  end
  if moon.fs.is_dir("server/migrations") then
    local files = {}
    for _, e in ipairs(moon.fs.list("server/migrations")) do
      if not e.dir and e.name:match("%.sql$") then files[#files + 1] = e.name end
    end
    table.sort(files)
    for _, f in ipairs(files) do
      if not db:one("SELECT name FROM moon_migrations WHERE name = ?", { f }) then
        local sql = moon.fs.read("server/migrations/" .. f)
        db:transaction(function()
          db:exec(sql)
          db:exec("INSERT INTO moon_migrations (name, at) VALUES (?, ?)", { f, now_s() })
        end)
        moon.sys.log("info", "migration " .. f .. " applied")
      end
    end
  end
  return db
end

-- ------------------------------------------------------------------ accounts

local SESSION_DAYS = 30

local function public_user(u)
  return { id = u.id, name = u.name, display = u.display or u.name or ("guest" .. u.id), guest = u.guest == 1 }
end

local function new_session(user_id)
  local token = moon.crypto.token()
  local t = now_s()
  M.db:exec("INSERT INTO sessions (token_hash, user_id, created, expires) VALUES (?, ?, ?, ?)",
    { moon.crypto.sha256(token), user_id, t, t + SESSION_DAYS * 86400 })
  return token
end

---The user a session token belongs to (nil when unknown, expired or banned).
function M.user_for_token(token)
  local row = M.db:one([[SELECT u.* FROM sessions s JOIN users u ON u.id = s.user_id
    WHERE s.token_hash = ? AND s.expires > ?]], { moon.crypto.sha256(token), now_s() })
  if not row or row.banned == 1 then return nil end
  return row
end

local function valid_name(n)
  return type(n) == "string" and #n >= 3 and #n <= 24 and n:match("^[%w_%-%.]+$") ~= nil
end

function M.services.accounts()
  M.route("POST /api/auth/guest", { limit = 5, handler = function(req, res)
    local device = req.json and req.json.device
    if type(device) ~= "string" or #device < 16 or #device > 128 then return res:error(400, "device id required") end
    local u = M.db:one("SELECT * FROM users WHERE device = ?", { device })
    if not u then
      local _, id = M.db:exec("INSERT INTO users (device, guest, created) VALUES (?, 1, ?)", { device, now_s() })
      u = M.db:one("SELECT * FROM users WHERE id = ?", { id })
    end
    if u.banned == 1 then return res:error(403, "banned") end
    return { token = new_session(u.id), user = public_user(u) }
  end })

  -- register: a new account, or a guest (Bearer token) turning into a named one
  M.route("POST /api/auth/register", { limit = 10, handler = function(req, res)
    local b = req.json or {}
    if not valid_name(b.name) then return res:error(400, "name: 3-24 letters, digits, _ - .") end
    if type(b.password) ~= "string" or #b.password < 8 then return res:error(400, "password: at least 8 characters") end
    if M.db:one("SELECT id FROM users WHERE name = ?", { b.name }) then return res:error(409, "name taken") end
    local hash = moon.crypto.hash_password(b.password)
    local id
    if req.user and req.user.guest == 1 then
      id = req.user.id
      M.db:exec("UPDATE users SET name = ?, password = ?, guest = 0 WHERE id = ?", { b.name, hash, id })
    else
      _, id = M.db:exec("INSERT INTO users (name, password, guest, created) VALUES (?, ?, 0, ?)", { b.name, hash, now_s() })
    end
    local u = M.db:one("SELECT * FROM users WHERE id = ?", { id })
    return { token = new_session(id), user = public_user(u) }
  end })

  M.route("POST /api/auth/login", { limit = 10, handler = function(req, res)
    local b = req.json or {}
    local u = type(b.name) == "string" and M.db:one("SELECT * FROM users WHERE name = ?", { b.name })
    if not u or not u.password or not moon.crypto.verify_password(u.password, tostring(b.password or "")) then
      return res:error(401, "wrong name or password")
    end
    if u.banned == 1 then return res:error(403, "banned") end
    return { token = new_session(u.id), user = public_user(u) }
  end })

  M.route("POST /api/auth/logout", { auth = true, handler = function(req)
    local token = req.headers.authorization:match("%S+$")
    M.db:exec("DELETE FROM sessions WHERE token_hash = ?", { moon.crypto.sha256(token) })
    return { ok = true }
  end })

  M.route("GET /api/me", { auth = true, handler = function(req) return public_user(req.user) end })

  M.route("POST /api/me", { auth = true, handler = function(req, res)
    local display = req.json and req.json.display
    if type(display) ~= "string" or #display < 1 or #display > 32 then return res:error(400, "display: 1-32 characters") end
    M.db:exec("UPDATE users SET display = ? WHERE id = ?", { display, req.user.id })
    return public_user(M.db:one("SELECT * FROM users WHERE id = ?", { req.user.id }))
  end })
end

-- ------------------------------------------------------------------ cloud saves

function M.services.saves()
  local limit = conf().save_limit or 256 * 1024

  M.route("GET /api/saves", { auth = true, handler = function(req)
    return { slots = M.db:query("SELECT slot, version, updated FROM saves WHERE user_id = ? ORDER BY slot", { req.user.id }) }
  end })

  M.route("GET /api/saves/:slot", { auth = true, handler = function(req, res)
    local row = M.db:one("SELECT version, data, updated FROM saves WHERE user_id = ? AND slot = ?", { req.user.id, req.params.slot })
    if not row then return res:error(404, "no save") end
    res:header("etag", tostring(row.version))
    return row
  end })

  -- PUT with the version it was based on (If-Match header or body.base; 0 = new). A stale base
  -- answers 409 with the server's copy, so the client can merge or choose.
  M.route("PUT /api/saves/:slot", { auth = true, handler = function(req, res)
    local b = req.json or {}
    if type(b.data) ~= "string" then return res:error(400, "data (string) required") end
    if #b.data > limit then return res:error(413, "save too large") end
    if not req.params.slot:match("^[%w_%-]+$") or #req.params.slot > 32 then return res:error(400, "bad slot name") end
    local base = tonumber(req.headers["if-match"] or b.base or 0) or 0
    return M.db:transaction(function()
      local cur = M.db:one("SELECT version, data, updated FROM saves WHERE user_id = ? AND slot = ?", { req.user.id, req.params.slot })
      local cur_v = cur and cur.version or 0
      if base ~= cur_v then
        res:json({ error = "conflict", version = cur_v, data = cur and cur.data, updated = cur and cur.updated }, 409)
        return nil
      end
      local v = cur_v + 1
      M.db:exec([[INSERT INTO saves (user_id, slot, version, data, updated) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (user_id, slot) DO UPDATE SET version = excluded.version, data = excluded.data, updated = excluded.updated]],
        { req.user.id, req.params.slot, v, b.data, now_s() })
      res:header("etag", tostring(v))
      return { version = v }
    end)
  end })

  M.route("DELETE /api/saves/:slot", { auth = true, handler = function(req)
    M.db:exec("DELETE FROM saves WHERE user_id = ? AND slot = ?", { req.user.id, req.params.slot })
    return { ok = true }
  end })
end

-- ------------------------------------------------------------------ leaderboards

-- conf server.leaderboards = { time = { order = "asc" }, score = { order = "desc" } } (default: any
-- board name, higher is better, each player keeps their best).
local function board_def(name)
  local defs = conf().leaderboards
  if defs then return defs[name] end
  if type(name) == "string" and name:match("^[%w_%-]+$") and #name <= 32 then return {} end
end

function M.services.leaderboards()
  M.route("POST /api/scores/:board", { auth = true, handler = function(req, res)
    local def = board_def(req.params.board)
    if not def then return res:error(404, "no such board") end
    local b = req.json or {}
    local score = tonumber(b.score)
    if not score or score ~= score or score == math.huge or score == -math.huge then return res:error(400, "score (number) required") end
    local replay = b.replay
    if replay ~= nil and (type(replay) ~= "string" or #replay > (conf().replay_limit or 512 * 1024)) then
      return res:error(413, "replay too large")
    end
    local asc = def.order == "asc"
    local cur = M.db:one("SELECT score FROM scores WHERE board = ? AND user_id = ?", { req.params.board, req.user.id })
    local better = not cur or (asc and score < cur.score) or (not asc and score > cur.score) or def.keep == "latest"
    if better then
      M.db:exec([[INSERT INTO scores (board, user_id, score, meta, replay, updated) VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT (board, user_id) DO UPDATE SET score = excluded.score, meta = excluded.meta,
        replay = excluded.replay, updated = excluded.updated]],
        { req.params.board, req.user.id, score, b.meta and json.encode(b.meta) or nil, replay, now_s() })
    end
    local best = better and score or cur.score
    local rank = M.db:value("SELECT COUNT(*) + 1 FROM scores WHERE board = ? AND score " .. (asc and "<" or ">") .. " ?",
      { req.params.board, best })
    return { best = best, rank = rank, improved = better }
  end })

  M.route("GET /api/scores/:board", { handler = function(req, res)
    local def = board_def(req.params.board)
    if not def then return res:error(404, "no such board") end
    local asc = def.order == "asc"
    local limit = math.max(1, math.min(100, tonumber(req.query.limit) or 10))
    local offset = math.max(0, tonumber(req.query.offset) or 0)
    local rows = M.db:query(([[SELECT s.user_id, s.score, s.meta, COALESCE(u.display, u.name, 'guest' || u.id) AS name,
      s.replay IS NOT NULL AS has_replay FROM scores s JOIN users u ON u.id = s.user_id
      WHERE s.board = ? AND u.banned = 0 ORDER BY s.score %s, s.updated LIMIT ? OFFSET ?]]):format(asc and "ASC" or "DESC"),
      { req.params.board, limit, offset })
    for i, r in ipairs(rows) do
      r.rank = offset + i
      if r.meta then r.meta = json.decode(r.meta) end
      r.has_replay = r.has_replay == 1
    end
    local out = { board = req.params.board, entries = rows }
    if req.user then
      local mine = M.db:one("SELECT score FROM scores WHERE board = ? AND user_id = ?", { req.params.board, req.user.id })
      if mine then
        out.me = { score = mine.score, rank = M.db:value("SELECT COUNT(*) + 1 FROM scores WHERE board = ? AND score " ..
          (asc and "<" or ">") .. " ?", { req.params.board, mine.score }) }
      end
    end
    return out
  end })

  -- a replay attached to a score (friends watching each other's runs)
  M.route("GET /api/scores/:board/:user/replay", { handler = function(req, res)
    local r = M.db:one("SELECT replay FROM scores WHERE board = ? AND user_id = ?", { req.params.board, tonumber(req.params.user) or -1 })
    if not r or not r.replay then return res:error(404, "no replay") end
    return res:text(r.replay)
  end })
end

-- ------------------------------------------------------------------ achievements

-- data/achievements.lua (optional): { first_win = { goal = 1 }, collector = { goal = 50 } }; without
-- it any id is accepted with goal 1.
local function achievement_def(id)
  local data = moon.app and moon.app.data and moon.app.data.achievements
  if data then
    for k, v in pairs(data) do
      if k == id or (type(v) == "table" and v.id == id) then return v end
    end
    return nil
  end
  if type(id) == "string" and id:match("^[%w_%-%.]+$") and #id <= 64 then return { goal = 1 } end
end

function M.services.achievements()
  M.route("GET /api/achievements", { auth = true, handler = function(req)
    local rows = M.db:query("SELECT id, progress, unlocked FROM achievements WHERE user_id = ?", { req.user.id })
    return { achievements = rows }
  end })

  -- { id, progress? }: progress only grows; reaching the goal unlocks (once)
  M.route("POST /api/achievements", { auth = true, handler = function(req, res)
    local b = req.json or {}
    local def = achievement_def(b.id)
    if not def then return res:error(404, "unknown achievement") end
    local goal = def.goal or 1
    local progress = math.min(goal, tonumber(b.progress) or goal)
    local cur = M.db:one("SELECT progress, unlocked FROM achievements WHERE user_id = ? AND id = ?", { req.user.id, b.id })
    if cur and cur.progress >= progress then return { id = b.id, progress = cur.progress, unlocked = cur.unlocked, new = false } end
    local unlocked = (progress >= goal) and now_s() or nil
    M.db:exec([[INSERT INTO achievements (user_id, id, progress, unlocked) VALUES (?, ?, ?, ?)
      ON CONFLICT (user_id, id) DO UPDATE SET progress = excluded.progress,
      unlocked = COALESCE(achievements.unlocked, excluded.unlocked)]], { req.user.id, b.id, progress, unlocked })
    return { id = b.id, progress = progress, unlocked = unlocked, new = unlocked ~= nil and not (cur and cur.unlocked) }
  end })
end

-- ------------------------------------------------------------------ remote config

-- Values: conf server.config (defaults) overridden by the config table (admin). A rollout below
-- 100 gives the value to that percentage of users (stable per user and key).
local function bucket(user_id, key)
  local h = moon.crypto.sha256(tostring(user_id) .. ":" .. key)
  return tonumber(h:sub(1, 6), 16) % 100
end

function M.config_for(user)
  local out = moon.pack.copy(conf().config or {})
  for _, row in ipairs(M.db:query("SELECT key, value, rollout FROM config")) do
    if row.rollout >= 100 or (user and bucket(user.id, row.key) < row.rollout) then
      out[row.key] = json.decode(row.value)
    end
  end
  return out
end

function M.services.config()
  M.route("GET /api/config", function(req) return M.config_for(req.user) end)
end

-- ------------------------------------------------------------------ telemetry

function M.services.telemetry()
  M.route("POST /api/events", { limit = 2, handler = function(req, res)
    local list = req.json and req.json.events
    if type(list) ~= "table" or #list > 100 then return res:error(400, "events: a list of at most 100") end
    local uid = req.user and req.user.id
    M.db:transaction(function()
      for _, e in ipairs(list) do
        if type(e) == "table" and type(e.name) == "string" and #e.name <= 64 then
          M.db:exec("INSERT INTO events (user_id, name, data, at) VALUES (?, ?, ?, ?)",
            { uid, e.name, e.data ~= nil and json.encode(e.data) or nil, tonumber(e.t) or now_s() })
        end
      end
    end)
    return { ok = true, stored = #list }
  end })

  M.route("POST /api/crash", { limit = 5, handler = function(req, res)
    local b = req.json or {}
    if type(b.message) ~= "string" then return res:error(400, "message required") end
    local function cap(s, n) return type(s) == "string" and s:sub(1, n) or nil end
    M.db:exec("INSERT INTO crashes (user_id, message, traceback, version, platform, at) VALUES (?, ?, ?, ?, ?, ?)",
      { req.user and req.user.id, cap(b.message, 2000), cap(b.traceback, 20000), cap(b.version, 64), cap(b.platform, 64), now_s() })
    return { ok = true }
  end })
end

-- ------------------------------------------------------------------ admin

function M.services.admin()
  local function count(sql) return M.db:value(sql) or 0 end
  local has = function(t) return M.db:value("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", { t }) ~= nil end

  M.route("GET /api/admin/stats", { admin = true, handler = function()
    local s = { time = now_s() }
    if has("users") then s.users, s.guests = count("SELECT COUNT(*) FROM users"), count("SELECT COUNT(*) FROM users WHERE guest = 1") end
    if has("saves") then s.saves = count("SELECT COUNT(*) FROM saves") end
    if has("scores") then s.scores = count("SELECT COUNT(*) FROM scores") end
    if has("events") then s.events = count("SELECT COUNT(*) FROM events") end
    if has("crashes") then s.crashes = count("SELECT COUNT(*) FROM crashes") end
    if M.lobby then s.rooms, s.peers = M.lobby.counts() end
    return s
  end })

  M.route("GET /api/admin/users", { admin = true, handler = function(req)
    local q = "%" .. (req.query.q or "") .. "%"
    return { users = M.db:query([[SELECT id, name, display, guest, banned, created FROM users
      WHERE COALESCE(name, '') LIKE ? OR COALESCE(display, '') LIKE ? ORDER BY id DESC LIMIT 100]], { q, q }) }
  end })

  M.route("POST /api/admin/ban", { admin = true, handler = function(req, res)
    local b = req.json or {}
    local id = tonumber(b.user)
    if not id then return res:error(400, "user id required") end
    M.db:exec("UPDATE users SET banned = ? WHERE id = ?", { b.unban and 0 or 1, id })
    if not b.unban then M.db:exec("DELETE FROM sessions WHERE user_id = ?", { id }) end
    return { ok = true }
  end })

  M.route("POST /api/admin/config", { admin = true, handler = function(req, res)
    local b = req.json or {}
    if type(b.key) ~= "string" then return res:error(400, "key required") end
    if b.value == nil then
      M.db:exec("DELETE FROM config WHERE key = ?", { b.key })
    else
      M.db:exec([[INSERT INTO config (key, value, rollout) VALUES (?, ?, ?)
        ON CONFLICT (key) DO UPDATE SET value = excluded.value, rollout = excluded.rollout]],
        { b.key, json.encode(b.value), math.max(0, math.min(100, tonumber(b.rollout) or 100)) })
    end
    return { ok = true }
  end })

  M.route("GET /api/admin/crashes", { admin = true, handler = function(req)
    local n = math.max(1, math.min(200, tonumber(req.query.limit) or 20))
    return { crashes = M.db:query("SELECT * FROM crashes ORDER BY id DESC LIMIT ?", { n }) }
  end })

  M.route("GET /api/admin/events", { admin = true, handler = function(req)
    local n = math.max(1, math.min(500, tonumber(req.query.limit) or 50))
    if req.query.name then
      return { events = M.db:query("SELECT * FROM events WHERE name = ? ORDER BY id DESC LIMIT ?", { req.query.name, n }) }
    end
    return { events = M.db:query("SELECT name, COUNT(*) AS count FROM events GROUP BY name ORDER BY count DESC LIMIT ?", { n }) }
  end })

  M.route("DELETE /api/admin/scores/:board/:user", { admin = true, handler = function(req)
    M.db:exec("DELETE FROM scores WHERE board = ? AND user_id = ?", { req.params.board, tonumber(req.params.user) or -1 })
    return { ok = true }
  end })

  M.route("GET /api/admin/rooms", { admin = true, handler = function()
    return { rooms = M.lobby and M.lobby.room_list() or {} }
  end })
end

-- ------------------------------------------------------------------ start

local function admin_token()
  if conf().admin_token then return conf().admin_token end
  local path = "admin_token.txt"
  local saved = moon.fs.read_raw(path)
  if saved and #saved >= 32 then return (saved:gsub("%s+", "")) end
  local t = moon.crypto.token()
  moon.fs.write_raw(path, t .. "\n")
  moon.sys.log("info", "admin token written to " .. path .. " in the save directory")
  return t
end

---Set up services, the database and server/routes/*.lua; from now on HTTP requests on the game
---port reach M.handle. lobby: optional { counts = fn, room_list = fn } for admin routes.
function M.start(lobby)
  M.lobby = lobby
  local list = conf().services or { "accounts", "saves", "leaderboards", "achievements", "config", "telemetry", "admin" }
  local enabled = {}
  for _, name in ipairs(list) do
    if not M.services[name] then error("backend: unknown service '" .. tostring(name) .. "'", 0) end
    enabled[name] = M.services[name]
  end
  -- services that store per-user rows need accounts
  if (enabled.saves or enabled.leaderboards or enabled.achievements) and not enabled.accounts then
    error("backend: saves, leaderboards and achievements need the accounts service", 0)
  end
  local installers = enabled
  M.services = {}
  for name in pairs(installers) do M.services[name] = true end
  M.open_db()
  M.admin_token = admin_token()
  for _, name in ipairs({ "accounts", "saves", "leaderboards", "achievements", "config", "telemetry", "admin" }) do
    if installers[name] then installers[name]() end
  end
  if moon.fs.is_dir("server/routes") then
    local files = {}
    for _, e in ipairs(moon.fs.list("server/routes")) do
      if not e.dir and e.name:match("%.lua$") then files[#files + 1] = e.name end
    end
    table.sort(files)
    for _, f in ipairs(files) do
      local chunk = assert(loadfile("server/routes/" .. f))
      for pattern, def in pairs(chunk() or {}) do M.route(pattern, def) end
    end
  end
  -- conf server.static = { ["/play/"] = "web/mygame" }: files served natively
  for prefix, dir in pairs(conf().static or {}) do moon.net.static(prefix, dir) end
  M.route("GET /api/health", function() return { ok = true, time = now_s() } end)
  moon.net.http_serve(true)
  return M
end

return M
