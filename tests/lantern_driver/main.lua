-- End-to-end check of examples/topdown_rpg (part of `zig build test`):
--   moon2d examples/topdown_rpg --mount tests/lantern_driver --headless --frames 6000 -- play
-- The cat quest through dialogue, the night-watch side quest with real fights, rewards, and a
-- save/load round trip of the story and the inventory.
moon.conf.app = true
local app = require("moon.app")
local kit = moon.kit
local function wait(n) for _ = 1, n or 1 do coroutine.yield() end end
local function check(c, m) if not c then error("lv: " .. m, 2) end end
local function talk(s, who, choice)
  local n = s.world:find(who)
  local p = s.world:find("player")
  p:set_pos(n.x + 12, n.y)
  wait(2)
  s.runner:start(n.node)
  for _ = 1, 20 do
    local l = s.runner:line()
    if not l then break end
    if l.choices then s.runner:choose(choice or 1) else s.runner:advance() end
    wait(1)
  end
end
local co = coroutine.wrap(function()
  wait(5)
  local s = app.current()
  check(s._name == "play", "play")
  talk(s, "mira", 1)
  check(s.story:get("quest") == "cat", "quest cat " .. tostring(s.story:get("quest")))
  talk(s, "cat")
  check(s.story:get("quest") == "return" and s.world:find("cat").following, "cat follows")
  wait(30)
  talk(s, "mira")
  check(s.story:get("quest") == "done", "quest done")
  local p = s.world:find("player")
  check(kit.inventory.count(p.inventory, "lantern") == 1, "lantern given")
  -- side quest
  talk(s, "elder", 1)
  check(kit.quests.status(app.state.quests, "field") == "active", "field active: " .. tostring(kit.quests.status(app.state.quests, "field")))
  -- night: slimes come out; fight them
  s.state.time = 0.7
  wait(2)
  local slimes = s.world:tagged("slime")
  check(#slimes >= 3 and not slimes[1].hidden, "slimes out")
  p.stats.base.max_hp = 999; kit.stats.fill(p.stats, "hp")
  local killed = 0
  for _ = 1, 3000 do
    local sl = s.world:find("slime")
    if not sl or killed >= 3 then break end
    p:set_pos(sl.x - 12, sl.y)
    p.flip = false
    p.invuln = 1
    if kit.abilities.use(p.abilities, "swing", p.stats, p) then
      if require("rules").swing(p, 18) > 0 and sl._dead then killed = killed + 1 end
    end
    wait(1)
  end
  wait(2)
  check(kit.quests.status(app.state.quests, "field") ~= "active" or killed >= 3, "slimes killed " .. killed)
  local gold0 = app.state.gold
  talk(s, "elder")
  check(kit.quests.status(app.state.quests, "field") == "done", "field done: " .. tostring(kit.quests.status(app.state.quests, "field")))
  check(app.state.gold >= gold0 + 30, "reward gold")
  -- save, change, load
  check(app.save_game("slot1"), "save")
  s.story:set("quest", "none")
  check(app.load_game("slot1"), "load")
  wait(60)
  s = app.current()
  check(s.story:get("quest") == "done" and s.story:get("watch") == "done", "story restored")
  check(kit.inventory.count(s.world:find("player").inventory, "lantern") == 1, "inventory restored")
  print("lantern village ok: gold", app.state.gold, "slimes", killed)
  moon.sys.quit(0)
end)
function moon.update() co() end
