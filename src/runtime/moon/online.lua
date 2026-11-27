-- moon.online — the client side of a `moon2d serve` backend: accounts, cloud saves, leaderboards,
-- achievements, remote config, telemetry and desktop updates. Works on desktop and web.
--
--   conf.lua: online = { url = "https://game.example.com" }      (or moon.online.setup{ url = ... })
--   moon.online.login_guest(function(ok) ... end)                 -- automatic on first use
--   moon.online.save("slot1", moon.pack.encode(state), function(ok, err) end)
--   moon.online.submit_score("arcade", 4200)
--   moon.online.scores("arcade", { limit = 10 }, function(list, err) ... list.entries ... end)
--   moon.online.unlock("first_win")
--   moon.online.track("level_done", { level = 3, time = 41.2 })
--   moon.online.get("double_xp", false)                           -- remote config (after fetch_config)
--
-- Callbacks run at the start of a later tick. Offline-first: saves, scores, achievements and events
-- wait in a queue (kept in prefs) and go out when the server answers again.

local M = {
  url = nil, token = nil, user = nil, config = {}, reachable = nil,
  queue = {}, events = {}, retry_in = 0, flush_in = 0,
  -- on_conflict(slot, local_data, server) -> "local" | "server" | nil (see M.save)
  on_conflict = nil,
}

local prefs = moon.prefs
local json = moon.json

local function save_state()
  prefs.set("online.token", M.token)
  prefs.set("online.user", M.user)
  prefs.set("online.queue", M.queue)
end

---Configure (conf.lua `online` table is read automatically). opts: url, updates (URL path of the
---update files, default "/updates/").
function M.setup(opts)
  opts = opts or {}
  local c = (moon.conf and moon.conf.online) or {}
  M.url = (opts.url or c.url or M.url or "http://127.0.0.1:7777"):gsub("/+$", "")
  M.updates_path = opts.updates or c.updates or "/updates/"
  M.token = M.token or prefs.get("online.token")
  M.user = M.user or prefs.get("online.user")
  M.queue = prefs.get("online.queue") or M.queue
  M.config = prefs.get("online.config") or M.config
  M.ready = true
  return M
end

local function ensure_setup() if not M.ready then M.setup() end end

---A raw API call: method, path ("/api/..."), body (table -> JSON), cb(data, err, status).
function M.request(method, path, body, cb)
  ensure_setup()
  local headers = { ["content-type"] = "application/json" }
  if M.token then headers.authorization = "Bearer " .. M.token end
  return moon.http.request({
    url = M.url .. path, method = method, headers = headers,
    body = body ~= nil and json.encode(body) or nil,
  }, function(res)
    if res.status == 0 then
      M.reachable = false
      if cb then cb(nil, res.error or "offline", 0) end
      return
    end
    M.reachable = true
    local data
    if res.body and res.body ~= "" then
      local ok, v = pcall(json.decode, res.body)
      if ok then data = v end
    end
    if res.status == 401 and M.token and path ~= "/api/auth/guest" then
      -- the session ended (expired, logged out elsewhere): forget it; the next call logs in again
      M.token = nil
      save_state()
    end
    if res.status >= 200 and res.status < 300 then
      if cb then cb(data or {}, nil, res.status) end
    elseif cb then
      cb(nil, (type(data) == "table" and data.error) or ("HTTP " .. res.status), res.status, data)
    end
  end)
end

-- ------------------------------------------------------------------ accounts

local function device_id()
  local d = prefs.get("online.device")
  if not d then
    d = moon.crypto.token(24)
    prefs.set("online.device", d)
  end
  return d
end

local function signed_in(data)
  M.token, M.user = data.token, data.user
  save_state()
end

---Log in as this device's guest account (created on first use).
function M.login_guest(cb)
  M.request("POST", "/api/auth/guest", { device = device_id() }, function(data, err)
    if data then signed_in(data) end
    if cb then cb(data ~= nil, err) end
  end)
end

---Make sure there is a session (guest login when needed), then cb(true) or cb(false, err).
function M.ensure_login(cb)
  ensure_setup()
  if M.token then return cb(true) end
  M.login_guest(cb)
end

---A named account; a guest's progress moves with it.
function M.register(name, password, cb)
  M.request("POST", "/api/auth/register", { name = name, password = password }, function(data, err)
    if data then signed_in(data) end
    if cb then cb(data ~= nil, err) end
  end)
end

function M.login(name, password, cb)
  M.request("POST", "/api/auth/login", { name = name, password = password }, function(data, err)
    if data then signed_in(data) end
    if cb then cb(data ~= nil, err) end
  end)
end

function M.logout(cb)
  M.request("POST", "/api/auth/logout", nil, function() if cb then cb(true) end end)
  M.token, M.user = nil, nil
  save_state()
end

function M.rename(display, cb)
  M.ensure_login(function(ok, err)
    if not ok then return cb and cb(false, err) end
    M.request("POST", "/api/me", { display = display }, function(data, e)
      if data then M.user = data; save_state() end
      if cb then cb(data ~= nil, e) end
    end)
  end)
end

-- authed call: login first when needed
local function call(method, path, body, cb)
  M.ensure_login(function(ok, err)
    if not ok then return cb and cb(nil, err, 0) end
    M.request(method, path, body, cb)
  end)
end

-- ------------------------------------------------------------------ the offline queue

local function enqueue(item)
  M.queue[#M.queue + 1] = item
  save_state()
end

local function send_item(item, done)
  if item.kind == "save" then
    M._upload(item.slot, item.data, done)
  elseif item.kind == "score" then
    call("POST", "/api/scores/" .. item.board, { score = item.score, meta = item.meta, replay = item.replay }, function(d, err, status)
      done(d ~= nil or (status or 0) >= 400, d, err)
    end)
  elseif item.kind == "achievement" then
    call("POST", "/api/achievements", { id = item.id, progress = item.progress }, function(d, err, status)
      if d and d.new and M.on_unlock then M.on_unlock(item.id) end
      done(d ~= nil or (status or 0) >= 400, d, err)
    end)
  else
    done(true)
  end
end

---Send what is waiting (called by update every few seconds while there is something to send).
function M.flush()
  if M.flushing or #M.queue == 0 then return end
  M.flushing = true
  local item = M.queue[1]
  send_item(item, function(finished)
    M.flushing = false
    if finished then
      -- sent, or refused for good (4xx): either way it leaves the queue
      if M.queue[1] == item then table.remove(M.queue, 1) end
      save_state()
      if #M.queue > 0 then M.flush() end
    else
      M.retry_in = 10
    end
  end)
end

-- ------------------------------------------------------------------ cloud saves

-- the server version this device last saw, per account and slot
local function base_key(slot) return "online.save_base." .. tostring(M.user and M.user.id or 0) .. "." .. slot end
local function base_of(slot) return prefs.get(base_key(slot), 0) end
local function set_base(slot, v) prefs.set(base_key(slot), v) end

function M._upload(slot, data, done)
  call("PUT", "/api/saves/" .. slot, { data = data, base = base_of(slot) }, function(d, err, status, body)
    if d then
      set_base(slot, d.version)
      return done(true, d)
    end
    if status == 409 and body then
      local choice = M.on_conflict and M.on_conflict(slot, data, body) or nil
      if choice == "local" then
        set_base(slot, body.version)
        return M._upload(slot, data, done)
      elseif choice == "server" then
        set_base(slot, body.version)
        return done(true, nil, "conflict", body)
      end
      return done(true, nil, "conflict", body)
    end
    done(status ~= 0 and status >= 400, nil, err)
  end)
end

---Store a save string in the cloud. Offline: it waits in the queue. When the server's copy has
---moved on (another device), M.on_conflict(slot, local_data, server) decides: "local" overwrites,
---"server" keeps the server's (cb gets it as the 3rd argument), nil leaves it to the cb.
---cb(ok, err, server_copy)
function M.save(slot, data, cb)
  assert(type(data) == "string", "online.save: data must be a string (moon.pack.encode or json)")
  -- one pending upload per slot: the newest data replaces an older queued one
  for i = #M.queue, 1, -1 do
    if M.queue[i].kind == "save" and M.queue[i].slot == slot then table.remove(M.queue, i) end
  end
  M._upload(slot, data, function(finished, d, err, server)
    if not finished then enqueue({ kind = "save", slot = slot, data = data }) end
    if cb then cb(d ~= nil, err or (not finished and "offline" or nil), server) end
  end)
end

---Fetch a cloud save: cb(data_string_or_nil, err, version).
function M.load(slot, cb)
  call("GET", "/api/saves/" .. slot, nil, function(d, err, status)
    if d then set_base(slot, d.version) end
    if status == 404 then return cb(nil, nil, 0) end
    cb(d and d.data, err, d and d.version)
  end)
end

function M.saves(cb) call("GET", "/api/saves", nil, function(d, err) cb(d and d.slots, err) end) end

-- ------------------------------------------------------------------ leaderboards

---Submit a score (kept when it beats your best). opts: meta (table), replay (string, e.g. a .rec).
---cb(result {best, rank, improved} or nil, err); offline it waits in the queue.
function M.submit_score(board, score, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  opts = opts or {}
  local item = { kind = "score", board = board, score = score, meta = opts.meta, replay = opts.replay }
  send_item(item, function(finished, d, err)
    if not finished then enqueue(item) end
    if cb then cb(d, err or (not finished and "offline" or nil)) end
  end)
end

---Top scores: opts limit (10), offset. cb({ entries = {rank, name, score, meta, user_id}, me = {rank, score} }, err)
function M.scores(board, opts, cb)
  if type(opts) == "function" then cb, opts = opts, nil end
  opts = opts or {}
  local path = ("/api/scores/%s?limit=%d&offset=%d"):format(board, opts.limit or 10, opts.offset or 0)
  local f = M.token and call or M.request
  f("GET", path, nil, function(d, err) cb(d, err) end)
end

---A replay attached to someone's score: cb(text_or_nil, err).
function M.replay(board, user_id, cb)
  ensure_setup()
  moon.http.request({ url = ("%s/api/scores/%s/%d/replay"):format(M.url, board, user_id) }, function(res)
    if res.status == 200 then cb(res.body) else cb(nil, res.error or ("HTTP " .. res.status)) end
  end)
end

-- ------------------------------------------------------------------ achievements

---Unlock (or advance: progress toward the achievement's goal). Queued; M.on_unlock(id) fires when
---the server confirms a new unlock.
function M.unlock(id, progress)
  local item = { kind = "achievement", id = id, progress = progress }
  send_item(item, function(finished)
    if not finished then enqueue(item) end
  end)
end

function M.achievements(cb) call("GET", "/api/achievements", nil, function(d, err) cb(d and d.achievements, err) end) end

-- ------------------------------------------------------------------ remote config

---Fetch remote config (cached in prefs for offline starts): cb(config, err).
function M.fetch_config(cb)
  local f = M.token and call or M.request
  f("GET", "/api/config", nil, function(d, err)
    if d then
      M.config = d
      prefs.set("online.config", d)
    end
    if cb then cb(M.config, err) end
  end)
end

function M.get(key, default)
  local v = M.config[key]
  if v == nil then return default end
  return v
end

-- ------------------------------------------------------------------ telemetry

---Record an event (batched: sent every 30 s, or at 20 events).
function M.track(name, data)
  M.events[#M.events + 1] = { name = name, data = data, t = os.time and os.time() or nil }
  if #M.events >= 20 then M.flush_events() end
end

function M.flush_events()
  if #M.events == 0 then return end
  local batch = M.events
  M.events = {}
  local f = M.token and call or M.request
  f("POST", "/api/events", { events = batch }, function(d)
    if not d then
      -- keep them for the next try (bounded)
      for i = 1, math.min(#batch, 200 - #M.events) do M.events[#M.events + 1] = batch[i] end
    end
  end)
end

---Send a crash report (message, traceback); the error screen's text is a good source.
function M.report_crash(message, traceback, cb)
  M.request("POST", "/api/crash", {
    message = tostring(message), traceback = traceback, version = moon.conf and moon.conf.version,
    platform = moon.sys.platform and moon.sys.platform() or nil,
  }, function(d, err) if cb then cb(d ~= nil, err) end end)
end

-- ------------------------------------------------------------------ updates (desktop)

---Compare the server's manifest with the installed files: cb({ version, files = {...}, bytes } or nil, err).
---Nothing to do when info.files is empty.
function M.check_update(cb)
  ensure_setup()
  if not (moon.updater and moon.updater.install_dir()) then return cb(nil, "updates are for desktop builds") end
  moon.http.request({ url = M.url .. M.updates_path .. "manifest.json", decode = "json" }, function(res)
    if res.status ~= 200 or type(res.data) ~= "table" then return cb(nil, res.error or ("HTTP " .. res.status)) end
    local need, bytes = {}, 0
    for _, f in ipairs(res.data.files or {}) do
      if type(f.path) == "string" and type(f.sha256) == "string" and moon.updater.local_sha256(f.path) ~= f.sha256 then
        need[#need + 1] = f
        bytes = bytes + (f.size or 0)
      end
    end
    cb({ version = res.data.version, files = need, bytes = bytes })
  end)
end

---Download and install what check_update found. progress(done_files, total_files);
---done(ok, err): call moon.updater.restart() after ok to run the new version.
function M.install_update(info, progress, done)
  local i = 0
  local function next_file()
    i = i + 1
    local f = info.files[i]
    if not f then return done(true) end
    if progress then progress(i - 1, #info.files) end
    moon.http.request({ url = M.url .. M.updates_path .. f.path }, function(res)
      if res.status ~= 200 then return done(false, f.path .. ": " .. (res.error or ("HTTP " .. res.status))) end
      local ok, err = moon.updater.write(f.path, res.body, f.sha256)
      if not ok then return done(false, f.path .. ": " .. tostring(err)) end
      next_file()
    end)
  end
  next_file()
end

-- ------------------------------------------------------------------ per tick

---Advance timers (moon's boot loop calls this every tick once the module is loaded).
function M.update(dt)
  if not M.ready then return end
  M.retry_in = M.retry_in - dt
  if #M.queue > 0 and not M.flushing and M.retry_in <= 0 then
    M.retry_in = 3
    M.flush()
  end
  M.flush_in = M.flush_in - dt
  if M.flush_in <= 0 then
    M.flush_in = 30
    M.flush_events()
  end
end

return M
