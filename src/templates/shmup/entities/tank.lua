-- A tougher enemy (extends the drone): slow, many hit points, fires fans of bullets.
return {
  extends = "drone",
  health = { hp = 24, max = 24 },
  speed = 18,
  fire_every = 1.2,
  points = 500,

  update = function(e, dt)
    e.t = e.t + dt
    e.flash = math.max(0, e.flash - dt)
    if e.x > 250 then e.x = e.x - e.speed * 2 * dt else e.y = e.y0 + math.sin(e.t) * 40 end
    e.fire_t = e.fire_t - dt
    if e.fire_t <= 0 then
      e.fire_t = e.fire_every
      local base = math.pi + math.sin(e.t) * 0.5
      for i = -3, 3 do
        local a = base + i * 0.18
        e.world:spawn("enemy_shot", { x = e.x - 10, y = e.y, vel = { x = math.cos(a) * 70, y = math.sin(a) * 70 } })
      end
    end
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(e.flash > 0 and 0xffffffff or 0x5d275dff)
    g.rect("fill", e.x - 12, e.y - 9, 24, 18)
    g.set_color(0xef7d57ff)
    g.rect("fill", e.x - 16, e.y - 2, 6, 4)
    moon.hud.bar(e.x - 12, e.y - 14, 24, 2, e.health.hp, e.health.max, { color = 0xef7d57ff })
    g.set_color("white")
  end,
}
