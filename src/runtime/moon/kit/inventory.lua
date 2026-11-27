-- moon.kit.inventory — slots holding stacks of items.
--
--   local inv = moon.kit.inventory.new(20)                 -- 20 slots; keep it as e.inventory
--   local added, left = inventory.add(inv, "potion", 3)    -- fills existing stacks, then free slots
--   inventory.add(inv, "sword", 1, { durability = 40 })     -- items with data never stack
--   inventory.remove(inv, "potion", 2)                      -- returns how many were removed
--   inventory.count(inv, "potion"), inventory.has(inv, "potion", 2)
--   inventory.move(inv, 1, 5)                               -- swap, or merge equal stacks
--   inventory.take(inv, slot)                               -- empties a slot, returns its stack
--   for _, s in ipairs(inventory.items(inv)) do print(s.slot, s.id, s.n) end
--
-- Stack sizes come from the item's max_stack in the data table "items" (default 99; items with
-- an equipment slot default to 1).

local M = {}

function M.new(size)
  local inv = { size = size or 20, slots = {} }
  return inv
end

function M.item(id)
  return moon.data.find("items", id)
end

function M.max_stack(id)
  local d = M.item(id)
  if d and d.max_stack then return d.max_stack end
  if d and d.slot then return 1 end
  return 99
end

---Add n items. Returns how many were added and how many did not fit.
function M.add(inv, id, n, data)
  n = n or 1
  local left = n
  if data == nil then
    local max = M.max_stack(id)
    for i = 1, inv.size do
      local s = inv.slots[i]
      if s and s.id == id and s.data == nil and s.n < max then
        local put = math.min(max - s.n, left)
        s.n = s.n + put
        left = left - put
        if left == 0 then return n, 0 end
      end
    end
    for i = 1, inv.size do
      if not inv.slots[i] then
        local put = math.min(max, left)
        inv.slots[i] = { id = id, n = put }
        left = left - put
        if left == 0 then return n, 0 end
      end
    end
    return n - left, left
  end
  -- unique items: one per slot
  for i = 1, inv.size do
    if not inv.slots[i] then
      inv.slots[i] = { id = id, n = 1, data = data }
      left = left - 1
      if left == 0 then break end
    end
  end
  return n - left, left
end

---Would n items fit?
function M.fits(inv, id, n)
  local copy = { size = inv.size, slots = {} }
  for i = 1, inv.size do
    local s = inv.slots[i]
    if s then copy.slots[i] = { id = s.id, n = s.n, data = s.data } end
  end
  local _, left = M.add(copy, id, n or 1)
  return left == 0
end

---Remove up to n items (from the last stacks first). Returns how many were removed.
function M.remove(inv, id, n)
  n = n or 1
  local left = n
  for i = inv.size, 1, -1 do
    local s = inv.slots[i]
    if s and s.id == id then
      local take = math.min(s.n, left)
      s.n = s.n - take
      left = left - take
      if s.n == 0 then inv.slots[i] = nil end
      if left == 0 then break end
    end
  end
  return n - left
end

function M.count(inv, id)
  local c = 0
  for i = 1, inv.size do
    local s = inv.slots[i]
    if s and s.id == id then c = c + s.n end
  end
  return c
end

function M.has(inv, id, n) return M.count(inv, id) >= (n or 1) end

---Empty a slot and return its stack.
function M.take(inv, slot)
  local s = inv.slots[slot]
  inv.slots[slot] = nil
  return s
end

function M.get(inv, slot) return inv.slots[slot] end

---Move slot a to slot b: merge equal stacks (up to the stack size), otherwise swap.
function M.move(inv, a, b)
  local sa, sb = inv.slots[a], inv.slots[b]
  if not sa or a == b then return end
  if sb and sb.id == sa.id and not sa.data and not sb.data then
    local max = M.max_stack(sa.id)
    local put = math.min(max - sb.n, sa.n)
    sb.n = sb.n + put
    sa.n = sa.n - put
    if sa.n == 0 then inv.slots[a] = nil end
    return
  end
  inv.slots[a], inv.slots[b] = sb, sa
end

---Free slots left.
function M.free(inv)
  local f = 0
  for i = 1, inv.size do if not inv.slots[i] then f = f + 1 end end
  return f
end

---Stacks in slot order: { slot, id, n, data }.
function M.items(inv)
  local out = {}
  for i = 1, inv.size do
    local s = inv.slots[i]
    if s then out[#out + 1] = { slot = i, id = s.id, n = s.n, data = s.data } end
  end
  return out
end

---Compact and sort: by key(id) (default: the item's sort field, then name, then id), merging stacks.
function M.sort(inv, key)
  local list = {}
  for i = 1, inv.size do if inv.slots[i] then list[#list + 1] = inv.slots[i] end end
  key = key or function(id)
    local d = M.item(id)
    return string.format("%08d%s%s", d and d.sort or 0, d and d.name or "", id)
  end
  table.sort(list, function(x, y)
    local kx, ky = key(x.id), key(y.id)
    if kx ~= ky then return kx < ky end
    return (x.data and 1 or 0) < (y.data and 1 or 0)
  end)
  inv.slots = {}
  for _, s in ipairs(list) do
    if s.data then
      for i = 1, inv.size do
        if not inv.slots[i] then
          inv.slots[i] = s
          break
        end
      end
    else
      M.add(inv, s.id, s.n)
    end
  end
end

return M
