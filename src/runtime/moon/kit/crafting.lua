-- moon.kit.crafting — recipes that turn items into items, instantly or over time, optionally at a
-- station.
--
--   data/recipes.lua:  return { axe = { inputs = { wood = 2, stone = 1 }, outputs = { axe = 1 },
--                                       station = "bench", time = 3 } }
--   local ok, missing = crafting.can(inv, "axe", "bench")       -- missing = { wood = 1 }
--   crafting.craft(inv, "axe", "bench")                          -- instant (ignores time)
--   local q = crafting.queue()                                   -- timed crafting; save it
--   crafting.start(q, inv, "axe", "bench")                       -- takes the inputs now
--   for _, done in ipairs(crafting.update(q, dt, inv)) do toast(done.id) end   -- outputs added
--   crafting.known(station) -> recipe ids usable at a station

local inventory = require("moon.kit.inventory")

local M = { recipes = {} }

function M.define(id, recipe) M.recipes[id] = recipe end

function M.recipe(id)
  return M.recipes[id] or moon.data.find("recipes", id)
end

---Can recipe `id` be made from `inv` at `station`? Returns true, or false and what is missing
---({ item = count } or { station = "bench" }).
function M.can(inv, id, station)
  local r = M.recipe(id)
  if not r then return false, { recipe = id } end
  if r.station and r.station ~= station then return false, { station = r.station } end
  local missing
  for item, n in pairs(r.inputs or {}) do
    local have = inventory.count(inv, item)
    if have < n then
      missing = missing or {}
      missing[item] = n - have
    end
  end
  if missing then return false, missing end
  return true
end

local function take_inputs(inv, r)
  for item, n in pairs(r.inputs or {}) do inventory.remove(inv, item, n) end
end

local function give_outputs(inv, r)
  local left_over = {}
  for item, n in pairs(r.outputs or {}) do
    local _, left = inventory.add(inv, item, n)
    if left > 0 then left_over[item] = left end
  end
  return left_over
end

---Craft at once. Returns true and items that did not fit, or false and what is missing.
function M.craft(inv, id, station)
  local ok, why = M.can(inv, id, station)
  if not ok then return false, why end
  local r = M.recipe(id)
  take_inputs(inv, r)
  return true, give_outputs(inv, r)
end

function M.queue() return { jobs = {} } end

---Start a timed job (inputs are taken now). Returns true, or false and what is missing.
function M.start(q, inv, id, station)
  local ok, why = M.can(inv, id, station)
  if not ok then return false, why end
  local r = M.recipe(id)
  take_inputs(inv, r)
  q.jobs[#q.jobs + 1] = { id = id, left = r.time or 0 }
  return true
end

---Advance timed jobs; finished ones put their outputs into `inv`. Returns the finished jobs.
function M.update(q, dt, inv)
  local done = {}
  local j = 0
  for i = 1, #q.jobs do
    local job = q.jobs[i]
    job.left = job.left - dt
    if job.left <= 0 then
      job.overflow = give_outputs(inv, M.recipe(job.id))
      done[#done + 1] = job
    else
      j = j + 1
      q.jobs[j] = job
    end
  end
  for i = j + 1, #q.jobs do q.jobs[i] = nil end
  return done
end

---Recipe ids that can be made at `station` (nil = recipes without a station), sorted.
function M.known(station)
  local ids = {}
  local seen = {}
  local function add_all(t)
    for id, r in pairs(t or {}) do
      if not seen[id] and r.station == station then
        seen[id] = true
        ids[#ids + 1] = id
      end
    end
  end
  add_all(M.recipes)
  add_all(moon.data.tables.recipes)
  table.sort(ids)
  return ids
end

return M
