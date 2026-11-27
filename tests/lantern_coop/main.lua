-- Co-op check for examples/topdown_rpg (part of `zig build test`):
--   moon2d serve examples/topdown_rpg --mount tests/lantern_coop --bots 2
-- Each bot joins the co-op room and fights; passes once the two heroes have cleared 6 slimes
-- together (the count comes from the server room).
moon.conf.app = true

local args = moon.sys.args()
local port, name = args[1], args[2] or "bot"
local ticks = 0

function moon.load()
  moon.app.go("coop", { bot = true, name = name, url = "ws://127.0.0.1:" .. (port or "7777") .. "/ws" }, { transition = "none" })
end

function moon.update()
  ticks = ticks + 1
  local s = moon.app.current()
  if ticks > 5000 then error(name .. ": the field was not cleared in time (" .. tostring(s and s.cleared) .. ")") end
  if s and s._name ~= "coop" and ticks > 10 then error(name .. ": left the field: " .. tostring(s._name)) end
  if s and s._name == "coop" and (s.cleared or 0) >= 6 then
    local sess = s.session
    if sess.world:count("hero") ~= 2 then error(name .. ": expected two heroes") end
    moon.sys.log("info", ("%s: co-op ok (%d slimes cleared, wave %d)"):format(name, s.cleared, s.wave))
    moon.sys.quit(0)
  end
end
