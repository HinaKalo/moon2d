-- The player: WASD/stick to move, aim at the mouse (or with the right stick), dash through danger.
return {
  tags = { "player" },
  body = { w = 8, h = 6 },
  health = { hp = 5, max = 5 },
  speed = 90,
  aim = 0,          -- radians
  cooldown = 0,
  dash_t = 0, dash_cd = 0, invuln = 0, flash = 0,

  update = function(e, dt)
    e.cooldown = math.max(0, e.cooldown - dt)
    e.dash_cd = math.max(0, e.dash_cd - dt)
    e.invuln = math.max(0, e.invuln - dt)
    e.flash = math.max(0, e.flash - dt)

    -- aim: right stick when pushed, otherwise toward the mouse
    local ax, ay = moon.input.vector("aim_left", "aim_right", "aim_up", "aim_down")
    if ax * ax + ay * ay > 0.2 then
      e.aim = math.atan(ay, ax)
    elseif moon.input.last_device() ~= "gamepad" then
      local cam = moon.app.current().camera
      local mx, my = moon.input.mouse()
      if cam then mx, my = cam:to_world(mx, my) end
      e.aim = math.atan(my - (e.y - 4), mx - e.x)
    end
    e.flip = math.cos(e.aim) < 0

    local x, y = moon.input.vector("left", "right", "up", "down")
    if moon.input.pressed("dash") and e.dash_cd <= 0 and (x ~= 0 or y ~= 0) then
      e.dash_t, e.dash_cd, e.invuln = 0.15, 0.8, 0.25
      e.dash_x, e.dash_y = x, y
      moon.effects.burst("dash", 8, e.x, e.y - 3)
    end
    if e.dash_t > 0 then
      e.dash_t = e.dash_t - dt
      x, y = e.dash_x, e.dash_y
      e:move(x * 280 * dt, y * 280 * dt)
    else
      e:move(x * e.speed * dt, y * e.speed * dt)
    end

    if moon.input.down("fire") and e.cooldown <= 0 then
      e.cooldown = 0.14
      local s = 220
      local spread = (math.random() - 0.5) * 0.08
      e.world:spawn("bullet", {
        x = e.x + math.cos(e.aim) * 8, y = e.y - 4 + math.sin(e.aim) * 8,
        vel = { x = math.cos(e.aim + spread) * s, y = math.sin(e.aim + spread) * s },
      })
      moon.feel.kick(-math.cos(e.aim) * 0.6, -math.sin(e.aim) * 0.6)
    end
  end,

  on_damage = function(e, amount)
    if e.invuln > 0 then return false end   -- false cancels the damage
    e.invuln, e.flash = 1.0, 0.15
    local cam = moon.app.current().camera
    if cam then cam:shake(3, 0.2) end
  end,

  on_death = function(e)
    local score = moon.app.state.score
    local best = moon.prefs.best("best_score", score)
    moon.app.go("gameover", { lines = { "Score " .. score, best and "New best!" or ("Best " .. moon.prefs.get("best_score")) } })
  end,

  draw = function(e)
    local g = moon.gfx
    if e.invuln > 0 and math.floor(e.invuln * 20) % 2 == 0 then return end
    g.set_color(e.flash > 0 and 0xffffffff or 0x73eff7ff)
    g.circle("fill", e.x, e.y - 4, 5)
    g.set_color(0x1a1c2cff)
    g.line(e.x, e.y - 4, e.x + math.cos(e.aim) * 9, e.y - 4 + math.sin(e.aim) * 9, 2)
    g.set_color("white")
  end,
}
