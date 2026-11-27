-- A coin (LDtk entity "Coin"): spins and bobs; touching it scores.
local art = require("art")
local sfx = require("sounds")
local image

return {
  tags = { "coin" },
  body = { w = 8, h = 8, kind = "trigger", layer = 4 },
  t = 0,

  on_spawn = function(e) e.t = (e.id % 7) * 0.4 end,

  update = function(e, dt) e.t = e.t + dt end,

  on_touch = function(e, player)
    player.coins = player.coins + 1
    sfx.coin:play({ pitch = 1 + (player.coins % 5) * 0.05 })
    moon.effects.burst("sparkle", 16, e.x, e.y - 4)
    e:kill()
  end,

  draw = function(e)
    image = image or art.sheet(art.coin_frames, art.palette)
    local f = ({ 1, 2, 3, 2 })[math.floor(e.t * 8) % 4 + 1]
    moon.gfx.draw_quad(image, (f - 1) * 8, 0, 8, 8, e.x - 4, e.y - 8 + math.sin(e.t * 3) * 1.5)
  end,
}
