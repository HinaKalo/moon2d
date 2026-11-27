-- moon.kit.stats — base stats, modifiers by source, resource pools, levels.
--
--   local s = moon.kit.stats.new({ str = 5, def = 2, max_hp = 30, speed = 60 }, { hp = "max_hp" })
--   stats.add(s, "str", 3, "equip:weapon")              -- flat bonus from a source
--   stats.mul(s, "speed", 0.5, "status:slow")           -- +50% (multipliers add up: 1 + sum)
--   stats.set(s, "speed", 0, "status:root")             -- override (the last one wins)
--   stats.get(s, "str")                                 -- 8
--   stats.remove(s, "equip:weapon")                     -- drop everything from a source
--   stats.pool(s, "hp")                                  -- current hp (starts full); max from max_hp
--   stats.change(s, "hp", -7)                            -- returns the new value, clamped 0..max
--   stats.gain_xp(s, 120, curve)                         -- levels up through a curve; returns levels
--
-- `s` is plain data: keep it as an entity component (e.stats) and it saves with the entity.
-- Order: (base + sum of adds) * (1 + sum of muls), then the newest override.

local M = {}

---New stat block. pools maps pool name -> the stat that is its maximum (pools start full).
function M.new(base, pools)
  local s = { base = {}, mods = {}, pools = {}, level = 1, xp = 0 }
  for k, v in pairs(base or {}) do s.base[k] = v end
  for name, max_stat in pairs(pools or {}) do
    s.pools[name] = { max = max_stat, cur = nil }
  end
  for name, p in pairs(s.pools) do p.cur = M.get(s, p.max) end
  return s
end

local function add_mod(s, stat, op, value, source)
  s.mods[#s.mods + 1] = { stat = stat, op = op, v = value, src = source or "" }
  M.clamp_pools(s)
end

function M.add(s, stat, value, source) add_mod(s, stat, "add", value, source) end
function M.mul(s, stat, value, source) add_mod(s, stat, "mul", value, source) end
function M.set(s, stat, value, source) add_mod(s, stat, "set", value, source) end

---Remove every modifier from `source` (an equipment slot, a status, an aura...).
function M.remove(s, source)
  local j = 0
  for i = 1, #s.mods do
    local m = s.mods[i]
    if m.src ~= source then
      j = j + 1
      s.mods[j] = m
    end
  end
  for i = j + 1, #s.mods do s.mods[i] = nil end
  M.clamp_pools(s)
end

---Whether any modifier comes from `source`.
function M.has_source(s, source)
  for _, m in ipairs(s.mods) do if m.src == source then return true end end
  return false
end

---Final value of a stat.
function M.get(s, stat)
  local base = s.base[stat] or 0
  local add, mul, set = 0, 0, nil
  for _, m in ipairs(s.mods) do
    if m.stat == stat then
      if m.op == "add" then add = add + m.v
      elseif m.op == "mul" then mul = mul + m.v
      else set = m.v end
    end
  end
  if set ~= nil then return set end
  return (base + add) * (1 + mul)
end

---All final values (for display).
function M.all(s)
  local out, names = {}, {}
  for k in pairs(s.base) do names[k] = true end
  for _, m in ipairs(s.mods) do names[m.stat] = true end
  for k in pairs(names) do out[k] = M.get(s, k) end
  return out
end

-- pools ------------------------------------------------------------------------------------------

function M.pool(s, name)
  local p = s.pools[name]
  return p and p.cur or 0, p and M.get(s, p.max) or 0
end

function M.clamp_pools(s)
  for _, p in pairs(s.pools) do
    if p.cur then
      local max = M.get(s, p.max)
      if p.cur > max then p.cur = max end
    end
  end
end

---Change a pool by delta (clamped to 0..max). Returns the new value and the max.
function M.change(s, name, delta)
  local p = s.pools[name]
  if not p then error("stats: no pool '" .. tostring(name) .. "'", 2) end
  local max = M.get(s, p.max)
  p.cur = math.max(0, math.min(max, p.cur + delta))
  return p.cur, max
end

function M.fill(s, name)
  local p = s.pools[name]
  p.cur = M.get(s, p.max)
end

function M.empty(s, name)
  local p = s.pools[name]
  return p == nil or p.cur <= 0
end

-- levels -----------------------------------------------------------------------------------------

---XP needed to go from `level` to level + 1. curve: { base = 100, growth = 1.35 } (default), a list
---of totals per level, or a function(level) -> xp.
function M.xp_needed(level, curve)
  curve = curve or {}
  if type(curve) == "function" then return curve(level) end
  if curve[1] then return curve[level] or math.huge end
  return math.floor((curve.base or 100) * (curve.growth or 1.35) ^ (level - 1) + 0.5)
end

---Add XP; level up as often as it reaches the next threshold. Per level, `per_level` stat bonuses
---(e.g. { max_hp = 5, str = 1 }) are added to the base. Returns how many levels were gained.
function M.gain_xp(s, amount, curve, per_level)
  s.xp = s.xp + amount
  local gained = 0
  while s.xp >= M.xp_needed(s.level, curve) do
    s.xp = s.xp - M.xp_needed(s.level, curve)
    s.level = s.level + 1
    gained = gained + 1
    for k, v in pairs(per_level or {}) do s.base[k] = (s.base[k] or 0) + v end
    if curve and curve.max_level and s.level >= curve.max_level then
      s.xp = 0
      break
    end
  end
  if gained > 0 then
    for name in pairs(s.pools) do M.fill(s, name) end
  end
  return gained
end

return M
