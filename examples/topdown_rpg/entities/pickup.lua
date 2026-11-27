-- Loot on the ground: walk over it.
local kit = moon.kit

return {
  body = { w = 8, h = 8, kind = "trigger" },
  lifetime = 30,

  on_enter = function(e, who)
    if not who:is("player") or not who.inventory then return end
    if e.item == "gold" then
      moon.app.state.gold = moon.app.state.gold + e.n
    else
      local _, left = kit.inventory.add(who.inventory, e.item, e.n)
      if left > 0 then return end
    end
    local d = moon.data.find("items", e.item)
    moon.hud.log(("+%d %s"):format(e.n, d and d.name or e.item))
    e:kill()
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(e.item == "gold" and 0xffe066ff or (e.item == "potion" and 0xef7d57ff or 0x73eff7ff))
    g.circle("fill", e.x, e.y - 3, 3)
    g.set_color("white")
  end,
}
