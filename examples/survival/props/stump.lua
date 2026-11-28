-- prop kind: stump
local art = require("art")
local gather = require("gather")
return {
  id = 2, image = art.stump, scale = 4, hp = 1, drops = { log = 1 },
  regrow = { after = 90, into = "sapling" }, on_break = gather.on_break,
}
