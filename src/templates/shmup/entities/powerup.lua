-- A power-up: drifts left; the ship collects it for a wider spread (or a bomb at full power).
return {
  tags = { "pickup" },
  vel = { x = -30, y = 0 },
  lifetime = 10,
  t = 0,

  update = function(e, dt)
    e.t = e.t + dt
    local p = e.world:find("player")
    if p and math.abs(p.x - e.x) < 9 and math.abs(p.y - 3 - e.y) < 9 then
      local st = moon.app.state
      if st.power < 5 then
        st.power = st.power + 1
        moon.feel.popup("POWER", e.x, e.y - 8, { color = 0xa7f070ff })
      else
        st.bombs = st.bombs + 1
        moon.feel.popup("BOMB", e.x, e.y - 8, { color = 0xffcd75ff })
      end
      e:kill()
    end
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(math.floor(e.t * 6) % 2 == 0 and 0xa7f070ff or 0x38b764ff)
    g.rect("fill", e.x - 4, e.y - 4, 8, 8)
    g.set_color(0x1a1c2cff)
    g.print("P", e.x - 2, e.y - 4)
    g.set_color("white")
  end,
}
