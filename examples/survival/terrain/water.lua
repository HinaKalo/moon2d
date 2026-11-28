-- terrain type: water (16px tiles drawn at the 64px world tile size)
local art = require("art")
return {
  id = 1, image = art.water, frame = 16, base = art.base, edges = art.edges, corners = art.corners,
  priority = 0, solid = true, color = 0x3b5dc9ff,
}
