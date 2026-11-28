-- terrain type: sand (16px tiles drawn at the 64px world tile size)
local art = require("art")
return {
  id = 2, image = art.sand, frame = 16, base = art.base, edges = art.edges, corners = art.corners,
  priority = 1, cost = 1, color = 0xe8c170ff,
}
