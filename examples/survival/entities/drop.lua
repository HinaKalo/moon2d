-- An item lying on the ground (e.item); the player picks it up by walking over it.
local art = require("art")
local g = moon.gfx

return {
  tags = { "drop" },
  item = "log",
  draw = function(e)
    local bob = math.sin((e.world.tick + e.id * 7) * 0.12) * 2
    g.set_color(0x00000040)
    g.ellipse("fill", e.x, e.y, 7, 3)
    g.set_color("white")
    local img = art.icon(e.item)
    local w, h = img:size()
    g.draw(img, e.x, e.y - 3 + bob, 0, 2, 2, w / 2, h)
  end,
}
