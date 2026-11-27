-- A headless bot that walks through moon.online against `moon2d serve tests/online_game`.
-- Every step checks the server's answer; any failure raises (the bot, and the test, fail).
local online = moon.online
local args = moon.sys.args()
local name = args[2] or "bot"

local function check(cond, msg, a, b)
  if not cond then error(name .. ": " .. msg .. " " .. tostring(a) .. " " .. tostring(b), 2) end
end

-- run a callback-style call inside the script coroutine
local function await(f, ...)
  local co = coroutine.running()
  local n = select("#", ...)
  local argv = { ... }
  argv[n + 1] = function(...)
    local ok, err = coroutine.resume(co, ...)
    if not ok then error(err, 0) end
  end
  f(table.unpack(argv, 1, n + 1))
  return coroutine.yield()
end

local function get(path, token)
  return await(function(cb)
    moon.http.request({ url = online.url .. path, headers = token and { authorization = "Bearer " .. token } or nil, decode = "json" }, cb)
  end)
end

-- wait one tick (moon.update resumes the script)
local waiting_tick = false
local function next_tick()
  waiting_tick = true
  coroutine.yield()
end

local script = coroutine.create(function()
  -- a fresh device every run (the server's database outlives test runs)
  moon.prefs.set("online.device", nil)
  moon.prefs.set("online.token", nil)
  moon.prefs.set("online.queue", {})
  online.setup()

  local ok, err = await(online.login_guest)
  check(ok, "guest login", err)
  check(online.user.guest == true and online.user.id, "guest user")
  check(await(online.rename, "Bot " .. name), "rename")
  check(online.user.display == "Bot " .. name, "display name")

  -- cloud saves: upload, then a stale upload from "another device" resolved by on_conflict
  local okv = await(online.save, "slot1", "v1")
  check(okv, "first save")
  moon.prefs.set("online.save_base." .. online.user.id .. ".slot1", 0) -- pretend this device never saw version 1
  local conflicts = 0
  online.on_conflict = function(slot, mine, server)
    conflicts = conflicts + 1
    check(slot == "slot1" and mine == "v2" and server.data == "v1", "conflict payload")
    return "local"
  end
  check(await(online.save, "slot1", "v2"), "save after conflict")
  check(conflicts == 1, "one conflict", conflicts)
  local data, lerr, version = await(online.load, "slot1")
  check(data == "v2" and version == 2, "load", data, version or lerr)
  local missing = await(online.load, "nothing-here")
  check(missing == nil, "missing slot")

  -- leaderboards: higher is better on arcade, lower on speedrun
  local r1 = await(online.submit_score, "arcade", 100, { meta = { level = 3 }, replay = "MOONREC1 0 1" })
  check(r1 and r1.best == 100 and r1.improved, "first score", r1 and r1.best)
  local r2 = await(online.submit_score, "arcade", 50)
  check(r2 and r2.best == 100 and not r2.improved, "worse score kept best")
  local r3 = await(online.submit_score, "speedrun", 30.5)
  local r4 = await(online.submit_score, "speedrun", 20.25)
  check(r3 and r4 and r4.best == 20.25 and r4.improved, "asc board keeps the lowest")
  local list = await(online.scores, "arcade", { limit = 100 })
  check(list and list.me and list.me.score == 100, "my entry in the board")
  local found
  for _, e in ipairs(list.entries) do
    if e.user_id == online.user.id then found = e end
  end
  check(found and found.name == "Bot " .. name and found.meta.level == 3 and found.has_replay, "board entry fields")
  local replay = await(online.replay, "arcade", online.user.id)
  check(replay == "MOONREC1 0 1", "replay download", replay)
  local bad = await(online.submit_score, "no-such-board", 1)
  check(bad == nil, "unknown board refused")

  -- achievements (goal 1 by default)
  local unlocked = {}
  online.on_unlock = function(id) unlocked[#unlocked + 1] = id end
  online.unlock("first_win")
  for _ = 1, 120 do
    if #unlocked > 0 then break end
    next_tick()
  end
  check(unlocked[1] == "first_win", "unlock confirmed")
  local ach = await(online.achievements)
  check(ach and #ach == 1 and ach[1].id == "first_win" and ach[1].unlocked, "achievement list")

  -- remote config from conf server.config
  local cfg = await(online.fetch_config)
  check(cfg.motd == "hello" and online.get("double_xp") == false and online.get("missing", 7) == 7, "config")

  -- telemetry
  online.track("bot_step", { n = 1 })
  online.track("bot_step", { n = 2 })
  online.flush_events()
  check(await(online.report_crash, "test crash", "stack traceback:\n  main.lua:1"), "crash report")

  -- static files next to the API (the web build would live here)
  local page = await(function(cb) moon.http.request({ url = online.url .. "/" }, cb) end)
  check(page.status == 200 and page.body:find("moon2d static files", 1, true), "static index", page.status)
  local health = get("/api/health")
  check(health.status == 200 and health.data.ok, "API behind a / mount", health.status)

  -- custom routes and migrations
  local hello = get("/api/hello/moon?shout=1")
  check(hello.status == 200 and hello.data.hello == "moon" and hello.data.shout == true, "custom route")
  local echo = await(online.request, "POST", "/api/echo", { x = 1 })
  check(echo and echo.you == online.user.id and echo.got.x == 1, "authed custom route")
  local visits = get("/api/visits")
  check(visits.status == 200 and visits.data.visits >= 1, "migration table")
  local noauth = get("/api/me")
  check(noauth.status == 401, "auth required", noauth.status)

  -- a named account keeps the guest's progress
  local uname = "bot_" .. moon.crypto.token(4)
  check(await(online.register, uname, "correct horse"), "register")
  check(online.user.guest == false and online.user.name == uname, "named account")
  local same = await(online.load, "slot1")
  check(same == "v2", "progress kept after register")
  local okw = await(online.login, uname, "wrong password")
  check(not okw, "wrong password refused")
  check(await(online.login, uname, "correct horse"), "login")

  -- offline queue: the server is "down", then back
  local real = online.url
  online.url = "http://127.0.0.1:1"
  local queued = await(online.submit_score, "arcade", 500)
  check(queued == nil and #online.queue == 1, "queued while offline", #online.queue)
  online.url = real
  online.retry_in = 0
  for _ = 1, 300 do
    if #online.queue == 0 then break end
    next_tick()
  end
  check(#online.queue == 0, "queue flushed")
  local after = await(online.scores, "arcade", { limit = 1 })
  check(after.me and after.me.score == 500, "queued score arrived")

  -- desktop update from the server's /updates/ (installed under --install-dir)
  -- an old build on disk (the install dir survives test runs, so make one stale file)
  local old = "old build\n"
  check(moon.updater.write("game.txt", old, moon.crypto.sha256(old)), "stage an old file")
  local info, uerr = await(online.check_update)
  check(info and info.version == "2" and #info.files >= 1, "update check", uerr or (info and #info.files))
  local has_game = false
  for _, f in ipairs(info.files) do if f.path == "game.txt" then has_game = true end end
  check(has_game, "stale file listed")
  local okup, ierr = await(function(cb) online.install_update(info, nil, cb) end)
  check(okup, "update install", ierr)
  local again = await(online.check_update)
  check(again and #again.files == 0, "up to date after install", again and #again.files)

  moon.sys.log("info", name .. ": online ok (user " .. online.user.id .. ")")
  moon.sys.quit(0)
end)

local ticks = 0
local started = false
function moon.update()
  ticks = ticks + 1
  if ticks > 3000 then error(name .. ": timed out") end
  if not started or waiting_tick then
    started, waiting_tick = true, false
    local ok, err = coroutine.resume(script)
    if not ok then error(err, 0) end
  end
end
