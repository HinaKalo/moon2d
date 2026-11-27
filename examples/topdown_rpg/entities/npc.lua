-- A villager you can talk to: `node` names the conversation in data/dialogue.lua.
return {
  tags = { "npc" },
  body = { w = 10, h = 8, kind = "solid" },
  color = 0xb13e53ff,
  node = "elder",

  draw = function(e)
    local g = moon.gfx
    g.set_color(0x1a1c2c80)
    g.ellipse("fill", e.x, e.y, 5, 2)
    g.set_color(e.color)
    g.rect("fill", e.x - 4, e.y - 9, 8, 8, 2)
    g.set_color(0xffcd75ff)
    g.circle("fill", e.x, e.y - 12, 4)
    g.set_color(0x1a1c2cff)
    g.point(e.x + 2, e.y - 13)
    g.set_color("white")
  end,
}
