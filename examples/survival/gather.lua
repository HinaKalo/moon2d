-- Gathering: what breaking a prop drops, and the item drops lying on the ground.
local M = {}

---on_break for prop kinds: spawn the kind's `drops` ({ item = count }) around the prop.
function M.on_break(world, p, source)
  local drops = p.def.drops
  if not drops then return end
  local names = {}
  for item in pairs(drops) do names[#names + 1] = item end
  table.sort(names)
  local k = 0
  for _, item in ipairs(names) do
    for _ = 1, drops[item] do
      k = k + 1
      local a = k * 2.399 -- golden angle: drops fan out around the prop
      world:spawn("drop", { x = p.x + math.cos(a) * (8 + k * 3), y = p.y + 4 + math.sin(a) * (6 + k * 2), item = item })
    end
  end
end

---Hit the nearest gatherable prop in reach. Returns the prop's name when something was hit.
function M.gather(world, e, reach)
  for _, id in ipairs(world:props_near(e.x, e.y - 6, reach)) do
    local p = world:prop(id)
    if p and p.def and not p.def.inert then
      world:hit_prop(id, p.def.tool or 1, e)
      return p.name
    end
  end
  return nil
end

return M
