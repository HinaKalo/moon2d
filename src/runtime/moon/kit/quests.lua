-- moon.kit.quests — quests with objectives that advance on game events, rewards and a journal.
--
--   data/quests.lua:
--     return { slimes = { title = "Slime trouble", desc = "The mayor wants 5 slimes gone.",
--                         objectives = { { kind = "kill", target = "slime", n = 5, text = "Defeat slimes" },  -- or text_key (moon.locale)
--                                        { kind = "talk", target = "mayor", text = "Report to the mayor" } },
--                         ordered = true,                   -- objectives one after another
--                         rewards = { gold = 50, xp = 100, items = { potion = 2 } }, next = "cave" } }
--   local log = moon.kit.quests.new()            -- keep it in moon.app.state
--   quests.start(log, "slimes")
--   quests.notify(log, "kill", "slime")          -- also "collect" item n, "talk" npc, "reach" place,
--                                                --   "flag" name, or any custom kind
--   quests.watch(log, world)                     -- entity deaths in a moon.world count as "kill" <prefab>
--   quests.status(log, "slimes")                 -- nil | "active" | "ready" | "done"
--   quests.complete(log, "slimes", function(rewards) ... end)   -- once; starts `next` if any
--   for _, row in ipairs(quests.progress(log, "slimes")) do print(row.text, row.have, row.need) end
--
-- "have" objectives check a count each time: { kind = "have", target = "gel", n = 3 } with
-- quests.notify(log, "have", "gel", inventory.count(inv, "gel")).

local M = { defs = {} }

function M.define(id, def) M.defs[id] = def end

function M.def(id)
  local d = M.defs[id] or moon.data.find("quests", id)
  if not d then error("quests: no quest '" .. tostring(id) .. "' (data/quests.lua)", 3) end
  return d
end

function M.new() return { quests = {}, order = {}, tracked = nil } end

---Start a quest (no effect if it is already known). Returns true when it started now.
function M.start(log, id)
  if log.quests[id] then return false end
  local d = M.def(id)
  local q = { status = "active", counts = {} }
  for i = 1, #(d.objectives or {}) do q.counts[i] = 0 end
  log.quests[id] = q
  log.order[#log.order + 1] = id
  log.tracked = log.tracked or id
  M._check(log, id)
  return true
end

function M.status(log, id)
  local q = log.quests[id]
  return q and q.status or nil
end

local function obj_done(o, have) return have >= (o.n or 1) end

function M._check(log, id)
  local q = log.quests[id]
  if q.status ~= "active" then return end
  local d = M.def(id)
  for i, o in ipairs(d.objectives or {}) do
    if not obj_done(o, q.counts[i]) then return end
  end
  q.status = "ready"
  if d.auto then M.complete(log, id) end
end

---Report a game event. Returns a list of { quest, objective, have, need, done } that changed.
function M.notify(log, kind, target, n)
  local changes = {}
  for _, id in ipairs(log.order) do
    local q = log.quests[id]
    if q.status == "active" then
      local d = M.def(id)
      for i, o in ipairs(d.objectives or {}) do
        local current = not d.ordered or (i == 1 or obj_done(d.objectives[i - 1], q.counts[i - 1]))
        if current and o.kind == kind and (o.target == nil or o.target == target) and not obj_done(o, q.counts[i]) then
          local need = o.n or 1
          if kind == "have" then
            q.counts[i] = math.min(need, n or 0)
          else
            q.counts[i] = math.min(need, q.counts[i] + (n or 1))
          end
          changes[#changes + 1] = { quest = id, objective = i, have = q.counts[i], need = need, done = q.counts[i] >= need }
        end
      end
      M._check(log, id)
    end
  end
  return changes
end

---Turn in a ready quest: give(rewards, id) runs once; the follow-up quest starts. Returns true when done now.
function M.complete(log, id, give)
  local q = log.quests[id]
  if not q or q.status == "done" then return false end
  if q.status ~= "ready" then return false end
  q.status = "done"
  local d = M.def(id)
  if give then give(d.rewards or {}, id) end
  if M.on_complete then M.on_complete(id, d) end
  if log.tracked == id then log.tracked = nil end
  if d.next then M.start(log, d.next) end
  if not log.tracked then
    for _, other in ipairs(log.order) do
      if log.quests[other].status ~= "done" then log.tracked = other break end
    end
  end
  return true
end

---Objective rows for a journal or tracker: { text, have, need, done, current }.
function M.progress(log, id)
  local q = log.quests[id]
  local d = M.def(id)
  local rows = {}
  local blocked = false
  for i, o in ipairs(d.objectives or {}) do
    local have, need = q and q.counts[i] or 0, o.n or 1
    local done = have >= need
    local text = (o.text_key and moon.locale.t(o.text_key)) or o.text or (o.kind .. " " .. tostring(o.target or ""))
    rows[#rows + 1] = { text = text, have = have, need = need, done = done, current = not blocked and not done }
    if d.ordered and not done then blocked = true end
  end
  return rows
end

---Quest ids with a status ("active", "ready", "done"), in the order they started.
function M.list(log, status)
  local out = {}
  for _, id in ipairs(log.order) do
    if not status or log.quests[id].status == status then out[#out + 1] = id end
  end
  return out
end

---Count deaths in a moon.world as kill events (target = prefab name). Returns the listener handle.
function M.watch(log, world)
  return world:on("death", function(e)
    M.notify(log, "kill", e.prefab)
    for _, tag in ipairs(e:tag_list()) do
      if tag ~= e.prefab then M.notify(log, "kill", tag) end
    end
  end)
end

return M
