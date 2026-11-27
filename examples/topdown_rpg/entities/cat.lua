-- Mira's cat: waits by the well, follows you once found, then stays with Mira.
local util = moon.util

return {
  extends = "npc",
  body = { w = 8, h = 6, kind = "trigger" },     -- small, never in the way
  node = "cat",
  following = false,

  update = function(e, dt)
    if not e.following then return end
    local p = e.world:find("player")
    if not p then return end
    local tx, ty = p.x - (p.flip and -10 or 10), p.y + 4
    e.flip = tx < e.x
    e:set_pos(util.damp(e.x, tx, 4, dt), util.damp(e.y, ty, 4, dt))
  end,

  draw = function(e)
    local g = moon.gfx
    local f = e.flip and -1 or 1
    g.set_color(0xf4f4f4ff)
    g.ellipse("fill", e.x, e.y - 3, 5, 3)
    g.circle("fill", e.x + 4 * f, e.y - 6, 3)
    g.polygon("fill", { e.x + 2 * f, e.y - 8, e.x + 3 * f, e.y - 11, e.x + 5 * f, e.y - 8 })
    g.set_color(0x1a1c2cff)
    g.point(e.x + 5 * f, e.y - 7)
    g.set_color("white")
  end,
}
