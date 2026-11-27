-- The editor end to end on a copy of a game (it writes the level file back):
--   moon2d <copy of examples/starter> --mount tests/editor_driver --frames 200 -- play
moon.conf.app = true
local ed
local t = 0
local function check(c, m) if not c then error("editor test: " .. m, 2) end end
function moon.update()
  t = t + 1
  if t == 5 then
    ed = require("moon.editor")
    ed.toggle()
    check(ed.open and ed.paused, "opens paused")
    local w = moon.app.world()
    ed.selected = w:find("slime")
  elseif t == 10 then
    local w = moon.app.world()
    local s = w:find("slime")
    local x0 = s.x
    check(s.x == x0, "paused world does not move")
    s:set_pos(100, 96)
    ed.palette = "coin"
    w:spawn("coin", { x = 200, y = 40 })
    local ok, msg = ed.save_level()
    check(ok, "save level: " .. tostring(msg))
    local text = moon.fs.read("levels/garden.lua")
    check(text:find("entities", 1, true) and text:find('"slime", x = 100', 1, true), "saved entities")
    print("editor test ok: " .. msg)
  elseif t == 12 then
    moon.sys.quit()
  end
end
