-- End-to-end check of moon.kit inside a real game: the rpg template, driven headless.
--   moon2d src/templates/rpg --mount tests/rpg_driver --headless --frames 4000 --save-dir .moon-test-save/rpg -- play
-- Quest flow, loot pickups, equipment bonuses, a once-only chest, AI attacks, and a save/load round trip.

moon.conf.app = true

local kit = moon.kit
local app = require("moon.app")

local function check(cond, msg)
  if not cond then error("rpg test: " .. msg, 2) end
end

local function wait(n) for _ = 1, n or 1 do coroutine.yield() end end

local test = coroutine.wrap(function()
  wait(3)
  local play = app.current(true)
  check(play and play._name == "play", "starts in the village")
  local w = play.world
  local rules = require("rules")
  local p = w:find("player")
  local st = app.state
  check(st.quests and st.ledger, "scene load created the quest log and ledger")
  check(kit.inventory.count(p.inventory, "potion") == 2, "starting potions")

  -- the slimes come for the player (AI): wait until one attacks
  local hp0 = kit.stats.pool(p.stats, "hp")
  local slime = w:find("slime")
  p:set_pos(slime.x - 10, slime.y)
  for _ = 1, 240 do
    wait()
    if kit.stats.pool(p.stats, "hp") < hp0 then break end
  end
  check(kit.stats.pool(p.stats, "hp") < hp0, "a slime attacked the player")

  -- quest: start, kill three slimes, report
  kit.quests.start(st.quests, "slimes")
  for _ = 1, 3 do
    local s = w:find("slime")
    rules.hurt(s, 999, p)
  end
  wait(2)
  check(kit.quests.progress(st.quests, "slimes")[1].done, "three slime kills counted through the world")
  kit.quests.notify(st.quests, "talk", "elder")
  check(kit.quests.status(st.quests, "slimes") == "ready", "quest ready after reporting")
  kit.quests.complete(st.quests, "slimes", function(r)
    st.gold = st.gold + r.gold
    for item, n in pairs(r.items) do kit.inventory.add(p.inventory, item, n) end
  end)
  check(kit.inventory.count(p.inventory, "sword") == 1 and st.gold >= 20, "rewards paid")

  -- pickups from the slimes' loot: walk over them
  local gel_before = kit.inventory.count(p.inventory, "gel")
  for _, pk in ipairs({ table.unpack(w:query("item")) }) do
    if pk.item == "gel" then
      p:set_pos(pk.x, pk.y)
      p:move(0, 0.5)
    end
  end
  wait(2)
  check(kit.inventory.count(p.inventory, "gel") > gel_before, "gel picked up through triggers")

  -- equipment: the sword adds attack
  local atk0 = kit.stats.get(p.stats, "atk")
  for slot = 1, p.inventory.size do
    local s = kit.inventory.get(p.inventory, slot)
    if s and s.id == "sword" then kit.equipment.equip_from(p.equipment, p.inventory, slot, p.stats) end
  end
  check(kit.stats.get(p.stats, "atk") == atk0 + 4, "sword equipped: +4 attack")

  -- the chest pays once
  local chest = w:find("chest")
  local key = "chest:" .. tostring(chest.cell_x) .. "," .. tostring(chest.cell_y)
  local opened = 0
  for _ = 1, 3 do
    if kit.ledger.once(st.ledger, key, function() rules.drop(w, "chest", chest.x, chest.y + 14) end) then opened = opened + 1 end
  end
  check(opened == 1, "chest opened once")

  -- save, load: inventory, equipment bonus, gold, quest status
  local gold = st.gold
  check(app.save_game("slot1"), "save")
  kit.equipment.unequip(p.equipment, "weapon", p.stats)
  st.gold = 0
  check(app.load_game("slot1"), "load")
  wait(40)
  local w2 = app.current(true).world
  local p2 = w2:find("player")
  check(app.state.gold == gold, "gold restored")
  check(kit.equipment.get(p2.equipment, "weapon") == "sword", "sword still equipped after loading")
  check(kit.stats.get(p2.stats, "atk") == atk0 + 4, "equipment bonus rebuilt on load")
  check(kit.quests.status(app.state.quests, "slimes") == "done", "quest done after loading")
  check(kit.ledger.done(app.state.ledger, key), "ledger remembered the chest")
  moon.save.remove("slot1")

  print("rpg test ok")
  return "done"
end)

function moon.update()
  if test() == "done" then moon.sys.quit() end
end
