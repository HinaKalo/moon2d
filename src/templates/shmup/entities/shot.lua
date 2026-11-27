-- The player's bullet: hits the first enemy it touches.
return {
  tags = { "shot" },
  vel = { x = 300, y = 0 },
  lifetime = 1.2,
  shape = { w = 6, h = 2, color = 0xa7f070ff },

  update = function(e)
    for _, o in ipairs(e.world:near(e.x, e.y, 9, "enemy")) do
      o:damage(1, e)
      moon.effects.burst("spark", 3, e.x, e.y)
      e:kill()
      return
    end
  end,
}
