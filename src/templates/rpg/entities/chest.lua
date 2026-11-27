local kit = moon.kit
local rules = require("rules")

return {
  body = { w = 12, h = 10, kind = "solid" },

  update = function(e)
    local p = e.world:find("player")
    if e.open or not p or e:distance(p) > 22 or not moon.input.pressed("interact") then return end
    moon.input.consume("interact")
    -- the ledger pays out once, even across saves, reloads and replays
    kit.ledger.once(moon.app.state.ledger, "chest:" .. tostring(e.cell_x) .. "," .. tostring(e.cell_y), function()
      rules.drop(e.world, "chest", e.x, e.y + 14)
    end)
    e.open = true
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(e.open and 0x5d275dff or 0xef7d57ff)
    g.rect("fill", e.x - 6, e.y - 10, 12, 10)
    g.set_color("white")
  end,
}
