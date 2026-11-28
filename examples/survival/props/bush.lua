-- prop kind: bush
local art = require("art")
local gather = require("gather")
return {
  id = 6, image = art.bush, scale = 4, body = { w = 24, h = 8 }, hp = 1,
  becomes = "bush_empty", drops = { berries = 2 }, on_break = gather.on_break,
}
