return {
  extends = "scenery",
  draw = function(e)
    local g = moon.gfx
    g.set_color(0x5d3a2aff)
    g.rect("fill", e.x - 2, e.y - 7, 4, 7)
    g.set_color(0x257179ff)
    g.circle("fill", e.x, e.y - 12, 8)
    g.set_color(0x2f8a5cff)
    g.circle("fill", e.x - 2, e.y - 14, 4)
    g.set_color("white")
  end,
}
