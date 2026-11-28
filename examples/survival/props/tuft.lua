-- prop kind: tuft
local art = require("art")
local gather = require("gather")
return {
  id = 4, image = art.tuft, frame_size = art.tuft_size, variants = 3, scale = 4,
  hp = 1, becomes = "tuft_cut", drops = { grass = 1 }, on_break = gather.on_break,
}
