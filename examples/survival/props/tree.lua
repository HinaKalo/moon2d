-- prop kind: tree
local art = require("art")
local gather = require("gather")
return {
  id = 1, image = art.tree, frame_size = art.tree_size, variants = 2, scale = 4,
  body = { w = 16, h = 10 }, hp = 5, becomes = "stump", drops = { log = 2 },
  on_break = gather.on_break,
}
