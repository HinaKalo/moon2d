-- A headless rollback bot: different input patterns per bot, so the other side's predictions are
-- often wrong and get rolled back. Passes when 6 hash checks agreed and none disagreed.
local netplay = moon.netplay
local args = moon.sys.args()
local port = args[1] or "7792"
local name = args[2] or "bot"
local seed_k = #name + (name:byte(-1) or 0)

local session
local ticks = 0

local function setup(w, players)
  for p = 1, players do w:spawn("fighter", { x = 100 * p, y = 90, player = p }) end
end

local function step(w, inputs, dt)
  for _, e in ipairs(w.entities) do e:step_input(inputs[e.player] or {}, dt) end
  w:update(dt)
end

function moon.load()
  require("moon.app").load()
  session = netplay.connect("ws://127.0.0.1:" .. port .. "/ws", { name = name, reconnect = false })
  session:use_rollback({ setup = setup, step = step, delay = 2 })
  session:join({ mode = "quick" })
end

function moon.update(dt)
  ticks = ticks + 1
  netplay.pump()
  if session.state == "rejected" or session.state == "closed" then
    error(name .. ": " .. session.state .. ": " .. tostring(session.reason))
  end
  if (session.desyncs or 0) > 0 then error(name .. ": desync") end
  if ticks > 2000 then error(name .. ": timed out (synced " .. tostring(session.synced) .. ")") end
  local r = session.rollback
  if not r then return end
  local k = r.tick
  session:send_input({ x = (math.floor(k / (5 + seed_k % 7)) % 3) - 1, jump = (k + seed_k) % 11 == 0 })
  session:update(dt)
  if (session.synced or 0) >= 6 then
    moon.sys.log("info", ("%s: ok (tick %d, %d rollbacks, %d resimulated ticks, %d hash checks)"):format(
      name, r.tick, r.rollbacks, r.resim_ticks, session.synced))
    session:close()
    moon.sys.quit(0)
  end
end
