-- moon.kit.status — buffs and debuffs on a target: duration, stacking, periodic ticks, stat
-- modifiers (through moon.kit.stats with source "status:<id>").
--
--   local st = moon.kit.status.new()                       -- keep it as e.status
--   status.apply(st, "poison", { duration = 5, tick = 1, damage = 2, max_stacks = 3 })
--   status.apply(st, "haste", nil, e.stats)                -- definition from data/statuses.lua
--   local events = status.update(st, dt, e.stats)          -- { { "tick", id, stacks, def }, { "expire", id } }
--   for _, ev in ipairs(events) do if ev[1] == "tick" then e:damage(ev[4].damage * ev[3]) end end
--   status.has(st, "poison"), status.stacks(st, "poison"), status.clear(st, "poison", e.stats)
--
-- Definition fields: duration (seconds, nil = until cleared), tick (interval), max_stacks (1),
-- refresh ("duration" resets it on re-apply, default; "add" adds; "keep" leaves it), mods
-- ({ { "speed", "mul", -0.3 }, ... } applied per stack), debuff (true for cleansing),
-- any other field the game reads (damage, element, icon...). Definitions can come from the data
-- table "statuses" (moon.data) by id.

local stats_kit = require("moon.kit.stats")

local M = {}

local function def_of(id, def)
  if def then return def end
  local d = moon.data.find("statuses", id)
  if not d then error("status: no definition for '" .. tostring(id) .. "' (data/statuses.lua or pass one)", 3) end
  return d
end

function M.new() return { list = {} } end

local function find(st, id)
  for i, s in ipairs(st.list) do if s.id == id then return s, i end end
end

local function apply_mods(s, stats)
  if not stats then return end
  local src = "status:" .. s.id
  stats_kit.remove(stats, src)
  for _, m in ipairs(s.def.mods or {}) do
    local stat, op, v = m[1], m[2], m[3]
    for _ = 1, s.stacks do
      if op == "add" then stats_kit.add(stats, stat, v, src)
      elseif op == "mul" then stats_kit.mul(stats, stat, v, src)
      else stats_kit.set(stats, stat, v, src) end
    end
  end
end

---Apply (or re-apply) a status. Returns the entry { id, stacks, left, def }.
function M.apply(st, id, def, stats, opts)
  def = def_of(id, def)
  opts = opts or {}
  local s = find(st, id)
  local duration = opts.duration or def.duration
  if s then
    local maxs = def.max_stacks or 1
    if s.stacks < maxs then s.stacks = s.stacks + 1 end
    local refresh = def.refresh or "duration"
    if duration and s.left then
      if refresh == "duration" then s.left = math.max(s.left, duration)
      elseif refresh == "add" then s.left = s.left + duration end
    end
  else
    s = { id = id, stacks = 1, left = duration, t = 0, def = def, source = opts.source }
    st.list[#st.list + 1] = s
  end
  apply_mods(s, stats)
  return s
end

function M.has(st, id) return find(st, id) ~= nil end

function M.stacks(st, id)
  local s = find(st, id)
  return s and s.stacks or 0
end

---Remove a status (all stacks), or every debuff with id = "debuffs", or everything with nil.
function M.clear(st, id, stats)
  local j = 0
  for i = 1, #st.list do
    local s = st.list[i]
    local drop = id == nil or s.id == id or (id == "debuffs" and s.def.debuff)
    if drop then
      if stats then stats_kit.remove(stats, "status:" .. s.id) end
    else
      j = j + 1
      st.list[j] = s
    end
  end
  for i = j + 1, #st.list do st.list[i] = nil end
end

---Advance timers. Returns events: { "tick", id, stacks, def } and { "expire", id, stacks, def }.
function M.update(st, dt, stats)
  local events = {}
  local j = 0
  for i = 1, #st.list do
    local s = st.list[i]
    local d = s.def
    if d.tick then
      s.t = s.t + dt
      while s.t >= d.tick do
        s.t = s.t - d.tick
        events[#events + 1] = { "tick", s.id, s.stacks, d }
      end
    end
    local expired = false
    if s.left then
      s.left = s.left - dt
      expired = s.left <= 0
    end
    if expired then
      if stats then stats_kit.remove(stats, "status:" .. s.id) end
      events[#events + 1] = { "expire", s.id, s.stacks, d }
    else
      j = j + 1
      st.list[j] = s
    end
  end
  for i = j + 1, #st.list do st.list[i] = nil end
  return events
end

return M
