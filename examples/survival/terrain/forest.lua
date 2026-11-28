-- terrain type: forest (16px tiles drawn at the 64px world tile size)
local art = require("art")
return {
  id = 5, image = art.forest, frame = 16, base = art.base, edges = art.edges, corners = art.corners,
  priority = 4, cost = 1, color = 0x24734dff,
}
