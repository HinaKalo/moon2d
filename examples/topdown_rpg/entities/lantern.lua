-- A street lantern: the play scene gives each one a light that flickers and only burns at night.
return {
  extends = "scenery",
  tags = { "lantern" },
  body = { w = 4, h = 4, kind = "solid" },
  draw = function(e)
    local g = moon.gfx
    g.set_color(0x333c57ff)
    g.rect("fill", e.x - 1, e.y - 12, 2, 12)
    g.set_color(0xffcd75ff)
    g.rect("fill", e.x - 3, e.y - 17, 6, 6, 1)
    g.set_color("white")
  end,
}
