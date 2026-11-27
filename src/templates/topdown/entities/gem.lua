-- A pickup dropped by bats: drifts toward the player when close, heals and scores.
return {
  tags = { "pickup" },
  lifetime = 8,
  t = 0,

  update = function(e, dt)
    e.t = e.t + dt
    local p = e.world:find("player")
    if not p then return end
    local d = e:distance(p)
    if d < 40 then
      e.x = e.x + (p.x - e.x) * math.min(1, dt * 6)
      e.y = e.y + (p.y - e.y) * math.min(1, dt * 6)
    end
    if d < 6 then
      moon.app.state.score = moon.app.state.score + 25
      p:heal(1)
      moon.feel.popup("+25", e.x, e.y - 10, { color = 0xa7f070ff })
      e:kill()
    end
  end,

  draw = function(e)
    local g = moon.gfx
    if e.lifetime < 2 and math.floor(e.lifetime * 10) % 2 == 0 then return end
    local bob = math.sin(e.t * 5) * 1.5
    g.set_color(0xa7f070ff)
    g.polygon("fill", { e.x, e.y - 8 + bob, e.x + 3, e.y - 4 + bob, e.x, e.y + bob, e.x - 3, e.y - 4 + bob })
    g.set_color("white")
  end,
}
