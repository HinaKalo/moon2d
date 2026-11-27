-- A duelist: plain data the simulation (sim.lua) moves; this prefab only draws it.
return {
  tags = { "duelist" },
  hp = 3, cd = 0, dash_cd = 0, slash_t = 0, invuln = 1, down = 0, flash = 0,
  vx = 0, vy = 0, face_x = 1, face_y = 0,

  update = function(e, dt) e.flash = math.max(0, e.flash - dt) end,

  draw = function(e)
    local g = moon.gfx
    if e.down > 0 then
      g.set_color(0x333c57ff)
      g.ellipse("fill", e.x, e.y - 2, 7, 3)
      g.set_color("white")
      return
    end
    if e.invuln > 0 and math.floor(e.invuln * 20) % 2 == 0 then return end
    g.set_color(0x00000060)
    g.ellipse("fill", e.x, e.y, 6, 2)
    g.set_color(e.flash > 0 and 0xffffffff or e.color)
    g.circle("fill", e.x, e.y - 7, 6)
    g.set_color(0x1a1c2cff)
    local n = math.sqrt(e.face_x * e.face_x + e.face_y * e.face_y)
    g.circle("fill", e.x + e.face_x / n * 3, e.y - 8 + e.face_y / n * 2, 1.5)
    if e.slash_t > 0 then
      local a = math.atan(e.face_y, e.face_x)
      g.set_color(0xf4f4f4ff)
      g.arc("line", e.x, e.y - 6, 14, a - 1, a + 1)
    end
    for i = 1, e.hp do
      g.set_color(e.color)
      g.rect("fill", e.x - 7 + (i - 1) * 5, e.y - 18, 4, 2)
    end
    g.set_color("white")
  end,
}
