-- terrain type: grass (16px tiles drawn at the 64px world tile size)
local art = require("art")
return {
  id = 4, image = art.grass, frame = 16, base = art.base, edges = art.edges, corners = art.corners,
  priority = 3, cost = 1, color = 0x38b764ff,
}
