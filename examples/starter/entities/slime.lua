return {
  tags = { "enemy" },
  shape = { w = 12, h = 8, color = 0x38b764ff },
  body = { w = 12, h = 8 },
  vel = { x = 30, y = 0 },
  health = true,
  on_collide = function(e, other, hit)
    if hit.nx ~= 0 then e.vel.x = -e.vel.x end
    if other and other:is("player") then other:damage(1, e) end
  end,
}
