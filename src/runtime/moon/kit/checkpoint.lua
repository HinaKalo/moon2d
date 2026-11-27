-- moon.kit.checkpoint — respawn points and difficulty assists.
--
--   moon.kit.checkpoint.reach("bridge", x, y)         -- remember it (in moon.app.state) and autosave
--   local x, y = moon.kit.checkpoint.position()        -- where to respawn (nil before any)
--   moon.kit.checkpoint.respawn(player)                -- move the entity there
--   moon.kit.checkpoint.failed()                       -- count a death at the current checkpoint
--   local m = moon.kit.checkpoint.assist()             -- damage-taken multiplier after repeated deaths
--
-- Assist curve (conf.assist or checkpoint.curve): { { failures = 5, damage = 0.9 }, { failures = 10, damage = 0.8 } }.
-- Difficulty presets (conf.difficulty or the "difficulty" pref): easy / normal / hard multipliers for
-- damage taken, damage dealt and enemy health: checkpoint.difficulty().damage_taken ...

local M = {
  curve = { { failures = 5, damage = 0.92 }, { failures = 10, damage = 0.85 } },
  presets = {
    easy = { damage_taken = 0.6, damage_dealt = 1.25, enemy_hp = 0.8 },
    normal = { damage_taken = 1, damage_dealt = 1, enemy_hp = 1 },
    hard = { damage_taken = 1.5, damage_dealt = 0.9, enemy_hp = 1.3 },
  },
}

local function state()
  local app = package.loaded["moon.app"]
  local s = app and app.state or M._state
  if not s then
    M._state = {}
    s = M._state
  end
  s.checkpoint = s.checkpoint or { failures = {} }
  return s.checkpoint
end

---Activate a checkpoint (autosaves when moon.app is running, unless autosave = false).
function M.reach(id, x, y, opts)
  local c = state()
  local new = c.id ~= id
  c.id, c.x, c.y = id, x, y
  local app = package.loaded["moon.app"]
  if new and app and app.running and not (opts and opts.autosave == false) then app.autosave() end
  return new
end

function M.position()
  local c = state()
  return c.x, c.y, c.id
end

function M.respawn(e)
  local x, y = M.position()
  if x then
    if e.set_pos then e:set_pos(x, y) else e.x, e.y = x, y end
    if e.vel then e.vel.x, e.vel.y = 0, 0 end
  end
  return x ~= nil
end

function M.failed()
  local c = state()
  local key = c.id or "start"
  c.failures[key] = (c.failures[key] or 0) + 1
  return c.failures[key]
end

---Damage-taken multiplier from the assist curve for the current checkpoint.
function M.assist()
  local c = state()
  local n = c.failures[c.id or "start"] or 0
  local app = package.loaded["moon.app"]
  local curve = (app and app.conf.assist) or M.curve
  local m = 1
  for _, step in ipairs(curve) do
    if n >= step.failures then m = step.damage end
  end
  return m
end

---Current difficulty preset (multipliers), from the "difficulty" pref or conf.difficulty.
function M.difficulty()
  local app = package.loaded["moon.app"]
  local name = moon.prefs.get("difficulty") or (app and app.conf.difficulty) or "normal"
  return M.presets[name] or M.presets.normal, name
end

return M
