-- An enemy bullet: small and bright; touching the ship costs a life.
return {
  tags = { "enemy_shot" },
  vel = { x = -90, y = 0 },
  lifetime = 4,
  shape = { r = 2, color = 0xef7d57ff, lift = 0 },

  update = function(e)
    local p = e.world:find("player")
    if p and math.abs(p.x - e.x) < 4 and math.abs(p.y - 3 - e.y) < 3 then
      p:hit()
      e:kill()
    end
  end,
}
