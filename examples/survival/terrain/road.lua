-- terrain type: road (16px tiles drawn at the 64px world tile size)
local art = require("art")
return {
  id = 6, image = art.road, frame = 16, base = art.base, edges = art.edges, corners = art.corners,
  priority = 5, cost = 1, color = 0x9d7a52ff,
}
