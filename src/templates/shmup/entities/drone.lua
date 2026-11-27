-- The basic enemy: flies left in a pattern ("line", "sine" or "dive") and fires aimed shots.
return {
  tags = { "enemy" },
  health = { hp = 2, max = 2 },
  pattern = "line",
  speed = 60,
  t = 0,
  fire_every = 1.6,
  fire_t = 0.8,
  points = 50,
  flash = 0,

  on_spawn = function(e)
    e.y0 = e.y
    e.fire_t = e.fire_t + (e.id % 5) * 0.2
  end,

  update = function(e, dt)
    e.t = e.t + dt
    e.flash = math.max(0, e.flash - dt)
    e.x = e.x - e.speed * dt
    if e.pattern == "sine" then
      e.y = e.y0 + math.sin(e.t * 3) * 30
    elseif e.pattern == "dive" then
      local p = e.world:find("player")
      if p and e.t > 0.6 then e.y = e.y + (p.y - e.y) * math.min(1, dt * 1.5) end
    end
    if e.x < -20 then return e:kill() end
    e.fire_t = e.fire_t - dt
    local p = e.world:find("player")
    if p and e.fire_t <= 0 and e.x < 310 then
      e.fire_t = e.fire_every
      local a = math.atan(p.y - 3 - e.y, p.x - e.x)
      e.world:spawn("enemy_shot", { x = e.x - 6, y = e.y, vel = { x = math.cos(a) * 80, y = math.sin(a) * 80 } })
    end
    if p and math.abs(p.x - e.x) < 8 and math.abs(p.y - 3 - e.y) < 6 then p:hit() end
  end,

  on_damage = function(e) e.flash = 0.08 end,

  on_death = function(e)
    local st = moon.app.state
    st.score = st.score + e.points
    moon.effects.burst("boom", 16, e.x, e.y)
    if e.id % 7 == 0 then e.world:spawn("powerup", { x = e.x, y = e.y }) end
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(e.flash > 0 and 0xffffffff or 0xb13e53ff)
    g.polygon("fill", { e.x - 8, e.y, e.x + 6, e.y - 6, e.x + 3, e.y, e.x + 6, e.y + 6 })
    g.set_color(0xffcd75ff)
    g.circle("fill", e.x, e.y, 2)
    g.set_color("white")
  end,
}
