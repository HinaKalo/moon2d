local kit = moon.kit

return {
  body = { w = 8, h = 8, kind = "trigger" },

  draw = function(e)
    local g = moon.gfx
    g.set_color(e.item == "gold" and 0xffe066ff or 0x73eff7ff)
    g.circle("fill", e.x, e.y - 3, 3)
    g.set_color("white")
  end,

  on_enter = function(e, who)
    if not who:is("player") then return end
    if e.item == "gold" then
      moon.app.state.gold = moon.app.state.gold + e.n
    else
      local _, left = kit.inventory.add(who.inventory, e.item, e.n)
      if left > 0 then return end -- bag full: leave it on the ground
    end
    local d = moon.data.find("items", e.item)
    moon.hud.log(("+%d %s"):format(e.n, d and d.name or e.item))
    e:kill()
  end,
}
