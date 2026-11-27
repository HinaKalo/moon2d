-- A house door (decoration; the houses are closed tonight).
return {
  layer = "back",
  draw = function(e)
    local g = moon.gfx
    g.set_color(0x854c30ff)
    g.rect("fill", e.x - 5, e.y - 16, 10, 16)
    g.set_color(0xffcd75ff)
    g.point(e.x + 3, e.y - 8)
    g.set_color("white")
  end,
}
