-- A prefab: plain data (copied into each entity) plus functions (shared behavior).
return {
  tags = { "player" },
  shape = { w = 10, h = 12, color = 0xffcd75ff },  -- drawn until you give it a sprite = "key"
  body = { w = 10, h = 8 },                         -- collision box, feet at (x, y)
  speed = 80,

  update = function(e, dt)
    local x, y = moon.input.vector("left", "right", "up", "down")
    if x ~= 0 then e.flip = x < 0 end
    e:move(x * e.speed * dt, y * e.speed * dt)
  end,
}
