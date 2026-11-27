-- A bullet: flies (vel component), dies on walls or after a second, hurts the first enemy it touches.
return {
  tags = { "bullet" },
  body = { w = 3, h = 3 },
  vel = { x = 0, y = 0 },
  lifetime = 1,
  shape = { r = 2, color = 0xffcd75ff, lift = 2 },

  update = function(e)
    for _, o in ipairs(e.world:near(e.x, e.y - 2, 7, "enemy")) do
      o:damage(1, e)
      moon.effects.burst("spark", 5, e.x, e.y - 2)
      e:kill()
      return
    end
  end,

  -- walls stop it (the vel component zeroes the blocked axis; a stopped bullet is done)
  on_collide = function(e, other)
    if not other then
      moon.effects.burst("spark", 5, e.x, e.y - 2)
      e:kill()
    end
  end,
}
