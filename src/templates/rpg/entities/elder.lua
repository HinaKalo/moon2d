local kit = moon.kit

local say = {
  none = "Slimes are eating my turnips. Defeat three of them for me?",
  active = "Still slimy out there...",
  done = "Thank you, hero. Keep the sword.",
}

return {
  tags = { "npc" },
  body = { w = 10, h = 8, kind = "solid" },

  update = function(e, dt)
    local p = e.world:find("player")
    e.near = p ~= nil and e:distance(p) < 24
    if not (e.near and moon.input.pressed("interact")) then return end
    moon.input.consume("interact")
    local log = moon.app.state.quests
    if kit.quests.status(log, "slimes") == nil then
      kit.quests.start(log, "slimes")
      moon.hud.banner("Slime trouble", "defeat 3 slimes")
    else
      kit.quests.notify(log, "talk", "elder")
      if kit.quests.status(log, "slimes") == "ready" then
        kit.quests.complete(log, "slimes", function(r)
          moon.app.state.gold = moon.app.state.gold + r.gold
          for item, n in pairs(r.items) do kit.inventory.add(p.inventory, item, n) end
          moon.hud.toast("Reward: Iron sword, 20 gold")
        end)
      end
    end
    local now = kit.quests.status(log, "slimes")
    moon.hud.log("Elder: " .. (now == "done" and say.done or say.active))
    if now == "active" and kit.quests.progress(log, "slimes")[1].have == 0 then
      moon.hud.log("Elder: " .. say.none)
    end
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(0xb13e53ff)
    g.rect("fill", e.x - 5, e.y - 14, 10, 14)
    if e.near then
      g.set_color(0xffcd75ff)
      g.print("E", e.x - 3, e.y - 26, { outline = 0x0b0d18ff })
    end
    g.set_color("white")
  end,
}
