return {
  extends = "scenery",
  body = { w = 12, h = 8, kind = "solid" },
  draw = function(e)
    local g = moon.gfx
    g.set_color(0x94b0c2ff)
    g.circle("fill", e.x, e.y - 6, 7)
    g.set_color(0x1a1c2cff)
    g.circle("fill", e.x, e.y - 6, 4)
    g.set_color("white")
  end,
}
