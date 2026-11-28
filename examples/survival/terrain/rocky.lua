-- terrain type: rocky (16px tiles drawn at the 64px world tile size)
local art = require("art")
return {
  id = 3, image = art.rocky, frame = 16, base = art.base, edges = art.edges, corners = art.corners,
  priority = 2, cost = 2, color = 0x7b8aa0ff,
}
