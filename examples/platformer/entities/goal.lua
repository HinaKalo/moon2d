-- The goal flag (LDtk entity "Goal"): reaching it wins.
local sfx = require("sounds")

return {
  body = { w = 16, h = 32, kind = "trigger", layer = 16 },

  on_touch = function(e, player)
    if e.reached then return end
    e.reached = true
    sfx.win:play()
    local total = moon.app.current().total_coins
    moon.app.go("victory", { title = "You made it!", lines = {
      ("coins %d / %d"):format(player.coins, total), ("time %.1f s"):format(player.time), ("falls %d"):format(player.deaths),
    } }, { duration = 1 })
  end,

  draw = function(e)
    local g = moon.gfx
    local x, y = e.x - 8, e.y - 32
    g.set_color(0xc0cbdcff)
    g.rect("fill", x + 7, y, 2, 32)
    g.set_color(0xb13e53ff)
    local wave = math.sin(moon.sys.time() * 6) * 2
    g.polygon("fill", { x + 9, y, x + 22, y + 4 + wave, x + 9, y + 9 })
    g.set_color("white")
  end,
}
