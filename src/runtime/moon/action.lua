-- moon.action — frame-data driven moves for action games (ARPGs, beat 'em ups, fighting games).
--
-- Three pieces:
--   moveset   move definitions with per-frame timing (usually straight from sprite animation data),
--             hit frames with hitboxes, cancel windows, root motion, invulnerable/armor frames, events
--   runner    plays one move at a time for an actor: current frame, active hits, cancel state,
--             one-hit-per-target bookkeeping
--   buffer    remembers button presses for a few ticks (pausable during hitstop), so inputs made a
--             little early are not lost
--   graph     prioritized edges "from move/state, on input, when condition -> to move"; `to` may be a
--             function that picks a move from the situation (contextual / auto-triggered moves)
--
--   local set = moon.action.moveset({
--     jab = { anim = "quick", speed = 1.5,
--             hits = { { frame = 4, box = { 6, -34, 30, 22 }, damage = 6 } },
--             cancel = { hit = 5, whiff = 7 }, motion = { { 0, 3, 80 } }, tags = { "light" } },
--   }, manifest.anims)
--   local runner = moon.action.runner(set, player)
--   local buffer = moon.action.buffer({ attack = 12, dodge = 8 })
--   local graph = moon.action.graph({
--     { input = "attack", from = "free", to = "jab" },
--     { input = "attack", from = "jab", to = "cut", priority = 5 },
--     { input = "dodge", from = "*", to = "dodge", anytime = true, priority = 100 },
--   })
--   -- every tick:  buffer:update(); if pressed then buffer:press("attack") end
--   --              graph:step(runner, buffer, ctx); runner:update(dt)
--
-- Frames are 0-based (matching animation cue numbers). Boxes are {x, y, w, h} relative to the actor
-- origin for an actor facing right; use moon.action.world_box to place them in the world.

local M = {}

-- ============================================================================ moveset
local function to_set(list)
  local s = {}
  for _, v in ipairs(list or {}) do s[v] = true end
  return s
end

---Compile move definitions. `anims` maps anim names to {durations = {seconds per frame}}.
function M.moveset(defs, anims)
  for name, d in pairs(defs) do
    d.name = name
    local durs = d.durations
    if not durs then
      local a = anims and anims[d.anim]
      assert(a, ("action: move '%s' uses unknown anim '%s'"):format(name, tostring(d.anim)))
      durs = a.durations
    end
    local speed = d.speed or 1
    local first, last = d.first_frame or 0, d.last_frame or (#durs - 1)
    d._starts, d._durs = {}, {}
    local t = 0
    for f = first, last do
      local v = durs[f + 1] / speed
      d._starts[f] = t
      d._durs[f] = v
      t = t + v
    end
    d._first, d._last, d._total = first, last, t
    d.tagset = to_set(d.tags)
    d.hits = d.hits or {}
    local fa, la
    for i, h in ipairs(d.hits) do
      h.index = i
      h.frames = h.frames or 1
      fa = fa and math.min(fa, h.frame) or h.frame
      la = la and math.max(la, h.frame + h.frames - 1) or (h.frame + h.frames - 1)
    end
    d._first_active, d._last_active = fa, la
  end
  return defs
end

-- ============================================================================ runner
local Runner = {}
Runner.__index = Runner

function M.runner(set, owner)
  return setmetatable({ set = set, owner = owner, move = nil, name = nil, t = 0, frame = 0,
    connected = false, blocked = false, chain = 0, registry = {}, last_end = -1, ticks = 0 }, Runner)
end

local function fire(self)
  local ev = self.move.events and self.move.events[self.frame]
  if ev then
    if type(ev) == "function" then ev(self.owner, self) elseif self.on_event then self.on_event(ev, self) end
  end
end

---Start a move. opts.keep_chain continues the chain counter (used for cancels).
function Runner:play(name, opts)
  local d = self.set[name]
  if not d then error("action: unknown move '" .. tostring(name) .. "'", 2) end
  local prev = self.move
  if prev and prev.on_end then prev.on_end(self.owner, self, true) end
  self.chain = (opts and opts.keep_chain) and (self.chain + 1) or 1
  self.prev_name = self.name
  self.move, self.name, self.t, self.frame = d, name, 0, d._first
  self.connected, self.blocked, self.registry, self.ticks = false, false, {}, 0
  if d.on_start then d.on_start(self.owner, self) end
  fire(self)
  return d
end

---Stop the current move (no end callback unless `notify`).
function Runner:stop(notify)
  local d = self.move
  self.move, self.name = nil, nil
  if notify and d and d.on_end then d.on_end(self.owner, self, false) end
end

function Runner:playing(name)
  if name then return self.name == name end
  return self.move ~= nil
end

---Advance by dt seconds. Returns true while a move is playing.
function Runner:update(dt)
  local d = self.move
  if not d then return false end
  self.t = self.t + dt
  self.ticks = self.ticks + 1
  while self.frame < d._last and self.t >= d._starts[self.frame + 1] do
    self.frame = self.frame + 1
    fire(self)
    if self.move ~= d then return self.move ~= nil end -- an event switched moves
  end
  if self.t >= d._total then
    if d.loop then
      self.t = self.t - d._total
      self.frame, self.registry = d._first, {}
      fire(self)
    elseif d.hold then
      self.t = d._total
    else
      local nxt = d.next
      self.move, self.name = nil, nil
      if d.on_end then d.on_end(self.owner, self, false) end
      if nxt and not self.move then self:play(nxt) end
      return self.move ~= nil
    end
  end
  return true
end

---Progress through the move 0..1.
function Runner:progress()
  if not self.move then return 1 end
  return math.min(1, self.t / self.move._total)
end

---"startup" | "active" | "recovery" | nil (no move). Moves without hits are "recovery" throughout.
function Runner:phase()
  local d = self.move
  if not d then return nil end
  if not d._first_active then return "recovery" end
  if self.frame < d._first_active then return "startup" end
  if self.frame <= d._last_active then return "active" end
  return "recovery"
end

---Hits active on the current frame.
function Runner:active_hits()
  local out = {}
  local d = self.move
  if not d then return out end
  for _, h in ipairs(d.hits) do
    if self.frame >= h.frame and self.frame < h.frame + h.frames then out[#out + 1] = h end
  end
  return out
end

---Record that hit `h` touched `target`; returns false if it already did (one hit per target per hit).
function Runner:register(h, target)
  local r = self.registry[h.index]
  if not r then
    r = {}
    self.registry[h.index] = r
  end
  if r[target] then return false end
  r[target] = true
  return true
end

---Mark the move as having connected ("hit") or been blocked ("block"); opens on-hit cancel windows.
function Runner:connect(kind)
  if kind == "block" then self.blocked = true else self.connected = true end
end

---Whether another move may start now (cancel windows of the current move).
function Runner:cancelable()
  local d = self.move
  if not d then return true end
  local c = d.cancel
  if not c then return false end
  if c.any and self.frame >= c.any then return true end
  if self.connected and c.hit and self.frame >= c.hit then return true end
  if self.blocked and c.block and self.frame >= c.block then return true end
  if c.whiff and self.frame >= c.whiff then return true end
  return false
end

local function in_range(r, f)
  return r and f >= r[1] and f <= r[2]
end

function Runner:invulnerable() return self.move ~= nil and in_range(self.move.invuln, self.frame) end
function Runner:armored() return self.move ~= nil and in_range(self.move.armor, self.frame) end

---Root motion for the current frame: vx, vy (facing right) or nil.
function Runner:motion()
  local d = self.move
  if not d or not d.motion then return nil end
  if type(d.motion) == "function" then return d.motion(self.owner, self) end
  for _, m in ipairs(d.motion) do
    if self.frame >= m[1] and self.frame <= m[2] then return m[3] or 0, m[4] end
  end
  return nil
end

function Runner:has_tag(tag)
  return self.move ~= nil and self.move.tagset[tag] == true
end

-- ============================================================================ buffer
local Buffer = {}
Buffer.__index = Buffer

---Input buffer. windows = {input = ticks}. Presses older than their window expire.
function M.buffer(windows, default_window)
  return setmetatable({ windows = windows or {}, default = default_window or 8, items = {}, tick = 0, paused = false, log = {} }, Buffer)
end

function Buffer:press(name, data)
  self.items[#self.items + 1] = { name = name, tick = self.tick, data = data }
end

---Age the buffer by one tick (skip while paused, e.g. during hitstop).
function Buffer:update()
  if self.paused then return end
  self.tick = self.tick + 1
  local j = 0
  for i = 1, #self.items do
    local it = self.items[i]
    local w = self.windows[it.name] or self.default
    if self.tick - it.tick <= w then
      j = j + 1
      self.items[j] = it
    else
      self.log[#self.log + 1] = { name = it.name, result = "expired" }
    end
  end
  for i = j + 1, #self.items do self.items[i] = nil end
  if #self.log > 32 then table.remove(self.log, 1) end
end

function Buffer:has(name)
  for _, it in ipairs(self.items) do
    if name == nil or it.name == name then return true end
  end
  return false
end

---Ticks since the most recent press of `name` (nil if none buffered).
function Buffer:age(name)
  for i = #self.items, 1, -1 do
    if self.items[i].name == name then return self.tick - self.items[i].tick end
  end
  return nil
end

---Remove and return the oldest buffered press of `name`.
function Buffer:take(name)
  for i, it in ipairs(self.items) do
    if it.name == name then
      table.remove(self.items, i)
      self.log[#self.log + 1] = { name = name, result = "used" }
      return it
    end
  end
end

function Buffer:clear(name)
  if not name then
    self.items = {}
    return
  end
  local j = 0
  for i = 1, #self.items do
    if self.items[i].name ~= name then
      j = j + 1
      self.items[j] = self.items[i]
    end
  end
  for i = j + 1, #self.items do self.items[i] = nil end
end

-- ============================================================================ graph
local Graph = {}
Graph.__index = Graph

---edges: { input = "attack"|nil, from = "free"|"*"|move|"tag:x"|{...}, to = move|function(ctx, runner),
---          when = function(ctx, runner), priority = n, anytime = bool, keep_chain = bool, on = fn }
function M.graph(edges)
  for i, e in ipairs(edges) do e._order = i end
  table.sort(edges, function(a, b)
    local pa, pb = a.priority or 0, b.priority or 0
    if pa ~= pb then return pa > pb end
    return a._order < b._order
  end)
  return setmetatable({ edges = edges, last = nil }, Graph)
end

local function from_matches(from, runner)
  if from == nil or from == "free" then return runner.move == nil end
  if from == "*" then return true end
  if type(from) == "table" then
    for _, f in ipairs(from) do
      if from_matches(f, runner) then return true end
    end
    return false
  end
  if runner.move == nil then return false end
  if from:sub(1, 4) == "tag:" then return runner:has_tag(from:sub(5)) end
  return runner.name == from
end

---Find the first edge that can fire now. Returns edge, target move name.
function Graph:pick(runner, buffer, ctx)
  local cancelable = runner:cancelable()
  for _, e in ipairs(self.edges) do
    if (e.input == nil or buffer:has(e.input))
      and from_matches(e.from, runner)
      and (runner.move == nil or e.anytime or cancelable)
      and (e.when == nil or e.when(ctx, runner)) then
      local to = e.to
      if type(to) == "function" then to = to(ctx, runner) end
      if to then return e, to end
    end
  end
end

---Pick an edge and start its move (consuming the input). Returns the move name or nil.
function Graph:step(runner, buffer, ctx)
  local e, to = self:pick(runner, buffer, ctx)
  if not e then return nil end
  if e.input then buffer:take(e.input) end
  local chained = runner.move ~= nil or e.keep_chain
  runner:play(to, { keep_chain = chained })
  self.last = { input = e.input, to = to, from = runner.prev_name }
  if e.on then e.on(ctx, to, runner) end
  return to
end

-- ============================================================================ geometry
---World rectangle of a box {x, y, w, h} for an actor at (ox, oy) facing `facing` (1 or -1).
function M.world_box(box, ox, oy, facing, scale)
  scale = scale or 1
  local x, y, w, h = box[1] * scale, box[2] * scale, box[3] * scale, box[4] * scale
  if facing < 0 then x = -x - w end
  return ox + x, oy + y, w, h
end

function M.overlap(ax, ay, aw, ah, bx, by, bw, bh)
  return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah
end

M.Runner, M.Buffer, M.Graph = Runner, Buffer, Graph
return M
