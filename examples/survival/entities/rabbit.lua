-- A rabbit: hops around, bolts from the player, drops a morsel. Far from every player it sleeps
-- (chunked world) and costs nothing; on waking it just carries on.
local art = require("art")
local g = moon.gfx

return {
  tags = { "critter" },
  body = { w = 10, h = 6 },
  health = { hp = 1, max = 1 },
  speed = 70, dir_x = 0, dir_y = 0, think = 0, facing = 1, hop = 0,

  update = function(e, dt)
    e.think = e.think - dt
    local p = e.world:near(e.x, e.y, 110, "player")[1]
    if p then
      local dx, dy = e.x - p.x, e.y - p.y
      local d = math.max(1, math.sqrt(dx * dx + dy * dy))
      e.dir_x, e.dir_y, e.speed = dx / d, dy / d, 140
    elseif e.think <= 0 then
      e.think = 1 + math.random() * 2
      if math.random() < 0.4 then
        e.dir_x, e.dir_y = 0, 0
      else
        local a = math.random() * math.pi * 2
        e.dir_x, e.dir_y = math.cos(a), math.sin(a)
      end
      e.speed = 70
    end
    if e.dir_x ~= 0 or e.dir_y ~= 0 then
      e:move(e.dir_x * e.speed * dt, e.dir_y * e.speed * dt)
      if e.dir_x ~= 0 then e.facing = e.dir_x < 0 and -1 or 1 end
      e.hop = e.hop + dt
    end
  end,

  on_death = function(e)
    e.world:spawn("drop", { x = e.x, y = e.y, item = "meat" })
  end,

  draw = function(e)
    local fw, fh = art.rabbit_size[1], art.rabbit_size[2]
    local frame = (e.dir_x ~= 0 or e.dir_y ~= 0) and (math.floor(e.hop * 6) % 2) or 0
    g.set_color(0x00000040)
    g.ellipse("fill", e.x, e.y, 9, 3)
    g.set_color("white")
    g.draw_quad(art.rabbit(), frame * fw, 0, fw, fh, e.x, e.y, 0, 3 * e.facing, 3, fw / 2, fh)
  end,
}
