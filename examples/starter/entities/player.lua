return {
  tags = { "player" },
  shape = { w = 10, h = 14, color = 0xffcd75ff },
  body = { w = 10, h = 14 },
  vel = true,
  health = { hp = 5, max = 5 },
  speed = 90, jump_speed = 230,
  update = function(e, dt)
    local dir = (moon.input.down("right") and 1 or 0) - (moon.input.down("left") and 1 or 0)
    e.vel.x = dir * e.speed
    if dir ~= 0 then e.flip = dir < 0 end
    if moon.input.pressed("jump", 6) and e:grounded() then
      moon.input.consume("jump")
      e.vel.y = -e.jump_speed
    end
    if e.y > e.world.bottom then e:damage(99) end
  end,
  on_damage = function(e, n)
    if (e.invuln or 0) > 0 then return false end
    e.invuln = 1
    moon.hud.toast("ouch")
  end,
  on_death = function(e)
    moon.app.go("gameover", { lines = { "Coins: " .. moon.app.state.coins } })
  end,
}
