-- prop kind: tuft_cut
local art = require("art")
return { id = 5, image = art.tuft_cut, scale = 4, hp = 1, inert = true, regrow = { after = 45, into = "tuft" } }
