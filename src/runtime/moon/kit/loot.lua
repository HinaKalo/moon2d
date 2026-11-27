-- moon.kit.loot — drop tables: weighted entries, nested tables, quantity ranges, guaranteed drops.
--
--   data/loot.lua:
--     return {
--       slime = { rolls = 1, always = { { item = "gel", n = { 1, 2 } } },
--                 entries = { { item = "gold", n = { 3, 8 }, weight = 10 },
--                             { table = "gems", weight = 2 },
--                             { nothing = true, weight = 6 } } },
--       gems = { entries = { { item = "ruby", weight = 1, rarity = "rare" }, { item = "quartz", weight = 4 } } },
--     }
--   local drops = moon.kit.loot.roll("slime", rng)   -- { { item = "gel", n = 1 }, { item = "gold", n = 5 } }
--   loot.merge(drops)                                -- same items added together
--
-- rng is a moon.rng stream (use one per purpose, e.g. moon.rng.new(seed + 3), so drops stay
-- reproducible); nil falls back to math.random. rolls may be a number or { min, max }.

local M = { tables = {} }

function M.define(id, t) M.tables[id] = t end

local function table_of(id)
  if type(id) == "table" then return id end
  local t = M.tables[id] or moon.data.find("loot", id)
  if not t then error("loot: no table '" .. tostring(id) .. "' (data/loot.lua)", 3) end
  return t
end

local function rand_int(rng, a, b)
  if rng then return rng:int(a, b) end
  return math.random(a, b)
end

local function rand_float(rng)
  if rng then return rng:float() end
  return math.random()
end

local function amount(n, rng)
  if type(n) == "table" then return rand_int(rng, n[1], n[2]) end
  return n or 1
end

local function emit(out, e, rng, depth)
  if e.nothing then return end
  if e.table then
    M.roll_into(out, e.table, rng, depth + 1)
    return
  end
  local n = amount(e.n, rng)
  if n > 0 then out[#out + 1] = { item = e.item, n = n, rarity = e.rarity } end
end

function M.roll_into(out, id, rng, depth)
  depth = depth or 0
  if depth > 16 then error("loot: tables nest deeper than 16 (a cycle?)", 2) end
  local t = table_of(id)
  for _, e in ipairs(t.always or {}) do emit(out, e, rng, depth) end
  local entries = t.entries or {}
  local total = 0
  for _, e in ipairs(entries) do total = total + (e.weight or 1) end
  if total <= 0 then return out end
  local rolls = amount(t.rolls or 1, rng)
  for _ = 1, rolls do
    local pick = rand_float(rng) * total
    for _, e in ipairs(entries) do
      pick = pick - (e.weight or 1)
      if pick < 0 then
        emit(out, e, rng, depth)
        break
      end
    end
  end
  return out
end

---Roll a table. Returns a list of { item, n, rarity }.
function M.roll(id, rng)
  return M.roll_into({}, id, rng, 0)
end

---Combine equal items: { { item, n } } with one entry per item, in first-seen order.
function M.merge(drops)
  local out, at = {}, {}
  for _, d in ipairs(drops) do
    local i = at[d.item]
    if i then
      out[i].n = out[i].n + d.n
    else
      out[#out + 1] = { item = d.item, n = d.n, rarity = d.rarity }
      at[d.item] = #out
    end
  end
  return out
end

---Chance (0..1) that one roll of a table yields `item` (directly or through nested tables).
function M.chance(id, item, depth)
  depth = depth or 0
  if depth > 16 then return 0 end
  local t = table_of(id)
  local total = 0
  for _, e in ipairs(t.entries or {}) do total = total + (e.weight or 1) end
  if total <= 0 then return 0 end
  local p = 0
  for _, e in ipairs(t.entries or {}) do
    local w = (e.weight or 1) / total
    if e.item == item then p = p + w
    elseif e.table then p = p + w * M.chance(e.table, item, depth + 1) end
  end
  return p
end

return M
