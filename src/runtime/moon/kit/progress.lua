-- moon.kit.progress — achievements and play statistics that outlive save slots (stored in prefs),
-- with an unlock callback (moon.app shows a toast by default).
--
--   data/achievements.lua:
--     return { first_blood = { title = "First blood", desc = "Defeat an enemy", stat = "kills", goal = 1 },
--              hoarder = { title = "Hoarder", stat = "gold_earned", goal = 1000 },
--              secret_end = { title = "???", hidden = true } }
--   moon.kit.progress.add("kills", 1)            -- updates the stat, unlocks what reached its goal
--   moon.kit.progress.unlock("secret_end")       -- unlock directly
--   moon.kit.progress.unlocked("first_blood"), moon.kit.progress.stat("kills")
--   for _, a in ipairs(moon.kit.progress.list()) do print(a.id, a.title, a.have, a.goal, a.unlocked) end
--   moon.kit.progress.on_unlock = function(id, def) ... end
--
-- moon.online (later) mirrors unlocks to the server; the local record stays the source of truth.

local M = { key = "progress" }

local function data()
  local d = moon.prefs.get(M.key)
  if type(d) ~= "table" then d = { stats = {}, unlocked = {} } end
  d.stats = d.stats or {}
  d.unlocked = d.unlocked or {}
  return d
end

local function store(d) moon.prefs.set(M.key, d) end

local function defs() return moon.data.tables.achievements or M.defs or {} end

function M.define(list) M.defs = list end

function M.stat(name) return data().stats[name] or 0 end

function M.unlocked(id) return data().unlocked[id] ~= nil end

local function do_unlock(d, id)
  if d.unlocked[id] then return false end
  d.unlocked[id] = os.time()
  local def = defs()[id] or {}
  if M.on_unlock then
    M.on_unlock(id, def)
  elseif package.loaded["moon.app"] and moon.app.running then
    moon.hud.toast("★ " .. (def.title or id))
  end
  return true
end

---Unlock an achievement. Returns true when it was new.
function M.unlock(id)
  local d = data()
  local new = do_unlock(d, id)
  if new then store(d) end
  return new
end

---Add to a statistic ("max" mode keeps the highest value instead). Returns newly unlocked ids.
function M.add(name, amount, mode)
  local d = data()
  local cur = d.stats[name] or 0
  if mode == "max" then
    d.stats[name] = math.max(cur, amount)
  else
    d.stats[name] = cur + (amount or 1)
  end
  local new = {}
  local ids = {}
  for id in pairs(defs()) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local a = defs()[id]
    if a.stat == name and d.stats[name] >= (a.goal or 1) and do_unlock(d, id) then new[#new + 1] = id end
  end
  store(d)
  return new
end

---Every achievement with progress: { id, title, desc, have, goal, unlocked, hidden }.
function M.list()
  local d = data()
  local out = {}
  for id, a in pairs(defs()) do
    local hidden = a.hidden and not d.unlocked[id]
    out[#out + 1] = {
      id = id, title = hidden and "???" or (a.title or id), desc = hidden and "" or (a.desc or ""),
      have = a.stat and math.min(d.stats[a.stat] or 0, a.goal or 1) or (d.unlocked[id] and 1 or 0),
      goal = a.goal or 1, unlocked = d.unlocked[id] ~= nil, hidden = a.hidden,
    }
  end
  table.sort(out, function(x, y) return x.id < y.id end)
  return out
end

---Forget everything (tests, "reset progress" buttons).
function M.reset() store({ stats = {}, unlocked = {} }) end

return M
