-- Moon Arena — the online duel from the arena-online template, plus a bot mode used by tests:
--   moon2d serve examples/arena --bots 2        two headless bots play a rollback match over real
--                                               sockets; each checks the state hashes agreed
-- Folders run through moon.app as usual (conf.lua app = true; this file only adds the bot hook).

local args = moon.sys.args()
local port, name = args[1], args[2]
local bot = port and port:match("^%d+$") ~= nil

local session, ticks = nil, 0

function moon.load()
  if not bot then return end
  local scene = moon.app.go("match", { mode = "online", bot = true, join = { mode = "quick" },
    url = "ws://127.0.0.1:" .. port .. "/ws" }, { transition = "none" })
  scene.bot_name = name
end

function moon.update()
  if not bot then return end
  ticks = ticks + 1
  local cur = moon.app.current()
  if cur and cur.session then session = cur.session end
  if ticks > 3600 then error(name .. ": the match did not finish") end
  if session and (session.desyncs or 0) > 0 then error(name .. ": desync") end
  if cur and (cur._name == "victory" or cur._name == "gameover") and session then
    local r = session.rollback
    if not r then error(name .. ": never started (" .. tostring(session.reason) .. ")") end
    if (session.synced or 0) < 3 then error(name .. ": only " .. tostring(session.synced) .. " hash checks") end
    moon.sys.log("info", ("%s: match over on %s (tick %d, %d rollbacks, %d hash checks)"):format(
      name, cur._name, r.tick, r.rollbacks, session.synced))
    moon.sys.quit(0)
  end
end
