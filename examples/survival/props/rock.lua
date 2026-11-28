-- prop kind: rock
local art = require("art")
local gather = require("gather")
return {
  id = 8, image = art.rock, frame_size = art.rock_size, variants = 2, scale = 5,
  body = { w = 36, h = 12 }, hp = 8, drops = { rock = 3 }, on_break = gather.on_break,
}
