-- An enemy: flutters toward the player, keeps a little distance from other bats, bites on touch.
return {
  tags = { "enemy" },
  body = { w = 8, h = 6 },
  health = { hp = 3, max = 3 },
  speed = 42,
  flash = 0,
  wobble = 0,

  on_spawn = function(e) e.wobble = math.random() * 6 end,

  update = function(e, dt)
    e.flash = math.max(0, e.flash - dt)
    e.wobble = e.wobble + dt * 8
    local p = e.world:find("player")
    if not p then return end
    local dx, dy = p.x - e.x, p.y - e.y
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 7 then
      p:damage(1, e)
      return
    end
    local vx, vy = dx / d, dy / d
    -- separation: do not stack on top of each other
    for _, o in ipairs(e.world:near(e.x, e.y, 10, "enemy")) do
      if o ~= e then
        local ox, oy = e.x - o.x, e.y - o.y
        local od = math.max(1, math.sqrt(ox * ox + oy * oy))
        vx, vy = vx + ox / od * 0.6, vy + oy / od * 0.6
      end
    end
    e.flip = vx < 0
    e:move(vx * e.speed * dt, vy * e.speed * dt + math.sin(e.wobble) * 0.3)
  end,

  on_damage = function(e) e.flash = 0.1 end,

  on_death = function(e)
    moon.app.state.score = moon.app.state.score + 10
    moon.effects.burst("pop", 12, e.x, e.y - 4)
    if math.random() < 0.35 then e.world:spawn("gem", { x = e.x, y = e.y }) end
  end,

  draw = function(e)
    local g = moon.gfx
    local flap = math.sin(e.wobble * 2) * 3
    g.set_color(e.flash > 0 and 0xffffffff or 0xb13e53ff)
    g.ellipse("fill", e.x, e.y - 5, 4, 3)
    g.polygon("fill", { e.x - 3, e.y - 5, e.x - 9, e.y - 7 - flap, e.x - 6, e.y - 3 })
    g.polygon("fill", { e.x + 3, e.y - 5, e.x + 9, e.y - 7 - flap, e.x + 6, e.y - 3 })
    g.set_color("white")
  end,
}
