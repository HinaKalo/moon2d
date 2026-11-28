-- prop kind: sapling
local art = require("art")
local gather = require("gather")
return {
  id = 3, image = art.sapling, scale = 4, hp = 1, drops = { sapling = 1 },
  regrow = { after = 60, into = "tree" }, on_break = gather.on_break,
}
