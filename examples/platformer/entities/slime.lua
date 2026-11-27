-- A slime (LDtk entity "Slime", field `range`): patrols; stomp it from above, or it hurts.
local art = require("art")
local sfx = require("sounds")
local image

return {
  tags = { "enemy" },
  body = { w = 12, h = 9, kind = "trigger", layer = 8 },
  range = 48, dir = 1, t = 0,

  on_spawn = function(e) e.home = e.x end,

  update = function(e, dt)
    e.t = e.t + dt
    e:set_pos(e.x + e.dir * 18 * dt, e.y)
    if math.abs(e.x - e.home) > e.range then e.dir = -e.dir end
  end,

  on_touch = function(e, player)
    local p = player._ctl
    if p.vy > 0 and p.y + p.h - 6 < e.y - 9 then
      p.vy = -200
      sfx.stomp:play()
      moon.app.current().camera:add_trauma(0.3)
      moon.effects.burst("sparkle", 20, e.x, e.y - 4)
      e:kill()
    else
      player:hurt()
    end
  end,

  draw = function(e)
    image = image or art.sheet(art.slime_frames, art.palette)
    local f = math.floor(e.t * 4) % 2
    moon.gfx.draw_quad(image, f * 12, 0, 12, 9, e.x, e.y - 9, 0, -e.dir, 1, 6, 0)
  end,
}
