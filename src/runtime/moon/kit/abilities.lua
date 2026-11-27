-- moon.kit.abilities — cooldowns, costs and charges of what an actor can do.
--
--   moon.kit.abilities.define("fireball", { cooldown = 2, cost = { mp = 5 }, range = 120 })
--   moon.kit.abilities.on("fireball", function(user, target, ab) ... end)    -- behavior (optional)
--   local ab = abilities.new({ "fireball", "dash" })            -- keep it as e.abilities
--   if abilities.use(ab, "fireball", e.stats, e, target) then ... end   -- pays, starts the cooldown, runs on()
--   abilities.update(ab, dt)
--   abilities.ready(ab, "fireball", e.stats)   -- true, or false + "cooldown" | "cost" | "charges" | "unknown"
--   abilities.remaining(ab, "fireball")        -- seconds of cooldown left, and charges
--
-- Definitions: abilities.define, or the data table "abilities" (data/abilities.lua) by id.
-- Fields: cooldown, cost = { pool = amount } (moon.kit.stats pools), charges + recharge (seconds
-- per charge), range, tags, and anything the game reads. Behavior stays out of the data: on(id, fn).

local stats = require("moon.kit.stats")

local M = { defs = {}, handlers = {} }

function M.define(id, def) M.defs[id] = def end
function M.on(id, fn) M.handlers[id] = fn end

function M.def(id)
  local d = M.defs[id] or moon.data.find("abilities", id)
  return d
end

function M.new(ids)
  local ab = { list = {}, cd = {}, charges = {}, recharge = {} }
  for _, id in ipairs(ids or {}) do M.learn(ab, id) end
  return ab
end

function M.learn(ab, id)
  for _, x in ipairs(ab.list) do if x == id then return end end
  ab.list[#ab.list + 1] = id
  local d = M.def(id) or {}
  ab.cd[id] = 0
  if d.charges then
    ab.charges[id] = d.charges
    ab.recharge[id] = 0
  end
end

function M.knows(ab, id) return ab.cd[id] ~= nil end

---Can `id` be used now? Returns true, or false and a reason.
function M.ready(ab, id, st)
  if ab.cd[id] == nil then return false, "unknown" end
  local d = M.def(id) or {}
  if d.charges then
    if (ab.charges[id] or 0) <= 0 then return false, "charges" end
  elseif ab.cd[id] > 0 then
    return false, "cooldown"
  end
  if d.cost and st then
    for pool, amount in pairs(d.cost) do
      if stats.pool(st, pool) < amount then return false, "cost" end
    end
  end
  return true
end

---Use an ability: pays the cost, starts the cooldown (or spends a charge) and runs the on() handler
---with (user, target, ab, def). Returns true (and the handler's result), or false and a reason.
function M.use(ab, id, st, user, target)
  local ok, why = M.ready(ab, id, st)
  if not ok then return false, why end
  local d = M.def(id) or {}
  if d.cost and st then
    for pool, amount in pairs(d.cost) do stats.change(st, pool, -amount) end
  end
  if d.charges then
    ab.charges[id] = ab.charges[id] - 1
    if ab.recharge[id] <= 0 then ab.recharge[id] = d.recharge or d.cooldown or 1 end
  else
    ab.cd[id] = d.cooldown or 0
  end
  local h = M.handlers[id]
  if h then return true, h(user, target, ab, d) end
  return true
end

function M.update(ab, dt)
  for _, id in ipairs(ab.list) do
    if ab.cd[id] > 0 then ab.cd[id] = math.max(0, ab.cd[id] - dt) end
    local d = M.def(id) or {}
    if d.charges and ab.charges[id] < d.charges then
      ab.recharge[id] = ab.recharge[id] - dt
      if ab.recharge[id] <= 0 then
        ab.charges[id] = ab.charges[id] + 1
        ab.recharge[id] = ab.charges[id] < d.charges and (d.recharge or d.cooldown or 1) or 0
      end
    end
  end
end

---Cooldown left (seconds) and charges left, plus the fraction 0..1 of the cooldown that has passed.
function M.remaining(ab, id)
  local d = M.def(id) or {}
  local cd = ab.cd[id] or 0
  if d.charges then
    local total = d.recharge or d.cooldown or 1
    local left = ab.recharge[id] or 0
    return left, ab.charges[id], total > 0 and 1 - left / total or 1
  end
  local total = d.cooldown or 0
  return cd, nil, total > 0 and 1 - cd / total or 1
end

---Is `target` within the ability's range of `user` (entities with x, y)?
function M.in_range(id, user, target)
  local d = M.def(id) or {}
  if not d.range then return true end
  local dx, dy = target.x - user.x, target.y - user.y
  return dx * dx + dy * dy <= d.range * d.range
end

return M
