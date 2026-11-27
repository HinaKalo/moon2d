-- The player's ship: 8-way movement inside the screen, a spread that widens with power, bombs.
local W, H = 320, 180

return {
  tags = { "player" },
  speed = 110,
  cooldown = 0,
  invuln = 2,          -- seconds of blinking after spawning
  layer = "front",

  update = function(e, dt)
    local st = moon.app.state
    e.cooldown = math.max(0, e.cooldown - dt)
    e.invuln = math.max(0, e.invuln - dt)
    local x, y = moon.input.vector("left", "right", "up", "down")
    local speed = moon.input.down("focus") and e.speed * 0.45 or e.speed
    e.x = math.max(8, math.min(W - 8, e.x + x * speed * dt))
    e.y = math.max(10, math.min(H - 6, e.y + y * speed * dt))

    if moon.input.down("fire") and e.cooldown <= 0 then
      e.cooldown = 0.1
      local n = math.min(st.power, 5)
      for i = 1, n do
        local a = (i - (n + 1) / 2) * 0.12
        e.world:spawn("shot", { x = e.x + 6, y = e.y - 3, vel = { x = math.cos(a) * 300, y = math.sin(a) * 300 } })
      end
    end
    if moon.input.pressed("bomb") and st.bombs > 0 then
      st.bombs = st.bombs - 1
      e.invuln = math.max(e.invuln, 1.5)
      moon.app.current().camera:shake(5, 0.4)
      for _, o in ipairs(e.world:tagged("enemy")) do o:damage(20, e) end
      for _, o in ipairs(e.world:tagged("enemy_shot")) do o:kill() end
      moon.effects.burst("boom", 60, e.x, e.y)
    end
  end,

  ---Called by enemy shots and bodies.
  hit = function(e)
    if e.invuln > 0 then return end
    local st = moon.app.state
    st.lives = st.lives - 1
    st.power = math.max(1, st.power - 1)
    moon.effects.burst("boom", 40, e.x, e.y)
    moon.app.current().camera:shake(4, 0.3)
    if st.lives <= 0 then
      e:kill()
      local best = moon.prefs.best("best_score", st.score)
      moon.app.go("gameover", { lines = { "Score " .. st.score, best and "New best!" or ("Best " .. moon.prefs.get("best_score")) } })
      return
    end
    e.invuln = 2
    e.x, e.y = 40, H / 2
  end,

  draw = function(e)
    if e.invuln > 0 and math.floor(e.invuln * 15) % 2 == 0 then return end
    local g = moon.gfx
    g.set_color(0x41a6f6ff)
    g.polygon("fill", { e.x + 8, e.y - 3, e.x - 6, e.y - 8, e.x - 3, e.y - 3, e.x - 6, e.y + 2 })
    g.set_color(0xffcd75ff)
    g.rect("fill", e.x - 9, e.y - 4, 3, 2)
    g.set_color(0x1a1c2cff)
    g.rect("fill", e.x, e.y - 4, 3, 2)
    g.set_color("white")
  end,
}
