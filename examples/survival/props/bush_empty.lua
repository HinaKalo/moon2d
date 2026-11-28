-- prop kind: bush_empty
local art = require("art")
return { id = 7, image = art.bush_empty, scale = 4, body = { w = 24, h = 8 }, hp = 1, inert = true, regrow = { after = 60, into = "bush" } }
