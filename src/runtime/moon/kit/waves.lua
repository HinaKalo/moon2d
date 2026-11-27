-- moon.kit.waves — spawn waves into a moon.world from data.
--
--   data/waves.lua:
--     return { forest = {
--       { delay = 1, banner = "Wave 1", spawn = { { "slime", 4, every = 0.6, at = "left" } } },
--       { wait = "clear", delay = 2, spawn = { { "slime", 3, at = "right" }, { "bat", 2, every = 1 } } },
--       { wait = "clear", delay = 3, banner = "Boss", spawn = { { "boss", 1, at = "center" } } },
--     } }
--   local wv = moon.kit.waves.new("forest")            -- state; save it with the scene
--   for _, ev in ipairs(waves.update(wv, dt, world, { points = { left = { 20, 100 }, right = { 300, 100 } } })) do
--     if ev[1] == "wave" then moon.hud.banner(ev[3] or ("Wave " .. ev[2])) end
--     if ev[1] == "done" then moon.app.go("victory") end
--   end
--
-- Each wave starts after the previous one finished spawning, plus `delay`; wait = "clear" also waits
-- until no entity with the enemy tag (opts.tag, default "enemy") is left. Spawn groups: prefab,
-- count, every (seconds between spawns), at (a point name, a list of names to cycle, or nil for
-- opts.default_point), props (extra fields for the entities).

local M = {}

local function def_of(id)
  if type(id) == "table" then return id end
  local d = moon.data.find("waves", id)
  if not d then error("waves: no wave list '" .. tostring(id) .. "' (data/waves.lua)", 3) end
  return d
end

function M.new(id)
  return { id = type(id) == "string" and id or nil, def = type(id) == "table" and id or nil, wave = 0, t = 0, groups = nil, done = false }
end

local function waves_of(wv) return wv.def or def_of(wv.id) end

local function point(opts, at, i)
  local pts = opts.points or {}
  local name = at
  if type(at) == "table" then name = at[(i - 1) % #at + 1] end
  local p = (name and pts[name]) or opts.default_point
  if type(p) == "function" then return p(name, i) end
  if p then return p[1], p[2] end
  return 0, 0
end

local function enemies_left(world, tag)
  return world:count(tag) > 0
end

---Advance; returns events: { "wave", n, banner }, { "spawn", entity, n }, { "done" } (once).
function M.update(wv, dt, world, opts)
  opts = opts or {}
  local events = {}
  if wv.done then return events end
  local list = waves_of(wv)
  local tag = opts.tag or "enemy"
  if not wv.groups then
    -- between waves
    local nextw = list[wv.wave + 1]
    if not nextw then
      if not enemies_left(world, tag) then
        wv.done = true
        events[#events + 1] = { "done" }
      end
      return events
    end
    if nextw.wait == "clear" and enemies_left(world, tag) then return events end
    wv.t = wv.t + dt
    if wv.t < (nextw.delay or 0) then return events end
    wv.wave = wv.wave + 1
    wv.t = 0
    wv.groups = {}
    for gi, g in ipairs(nextw.spawn or {}) do
      wv.groups[gi] = { left = g[2] or 1, t = 0, i = 0 }
    end
    events[#events + 1] = { "wave", wv.wave, nextw.banner }
  end
  local cur = list[wv.wave]
  local active = false
  for gi, g in ipairs(cur.spawn or {}) do
    local st = wv.groups[gi]
    if st.left > 0 then
      active = true
      st.t = st.t - dt
      while st.left > 0 and st.t <= 0 do
        st.i = st.i + 1
        local x, y = point(opts, g.at, st.i)
        local props = { x = x, y = y, wave = wv.wave }
        for k, v in pairs(g.props or {}) do props[k] = v end
        local e = world:spawn(g[1], props)
        events[#events + 1] = { "spawn", e, wv.wave }
        st.left = st.left - 1
        st.t = st.t + (g.every or 0)
        if (g.every or 0) <= 0 then st.t = 0 end
      end
    end
  end
  if not active then wv.groups = nil end
  return events
end

function M.current(wv) return wv.wave end
function M.total(wv) return #waves_of(wv) end
function M.finished(wv) return wv.done end

return M
