-- moon.world — entities as plain data, behavior in prefabs and systems.
--
--   moon.component("health", { hp = 10, max = 10 })              -- defaults; flags in a 3rd table
--   moon.prefab("slime", {
--     extends = "enemy", tags = { "enemy" },
--     health = { hp = 3 },                     -- component: merged over the component defaults
--     body = { w = 12, h = 10 },               -- collision box (moon.physics), feet at (x, y)
--     sprite = "slime",                        -- assets key (or anim = { name = "slime", play = "idle" })
--     speed = 40,                              -- any other plain value: per-instance default
--     update = function(e, dt) e:move(e.speed * dt, 0) end,
--     on_collide = function(e, other, hit) if hit.nx ~= 0 then e.speed = -e.speed end end,
--     on_death = function(e) e.world:spawn("puff", { x = e.x, y = e.y }) end,
--   })
--   local W = moon.world.new({ gravity = 600 })
--   local s = W:spawn("slime", { x = 40, y = 80 })
--   s:emit("hit", 3)          -- calls on_hit(s, 3) on the prefab (and world listeners)
--   s:damage(2); s:kill()     -- removal happens at the end of the tick
--   W:update(dt); W:draw()    -- W:query("health"), W:tagged("enemy"), W:find("player"), W:near(x, y, r)
--   local data = W:save(); W:load(data)            -- plain tables (save files)
--   local snap = W:snapshot(); W:restore(snap)     -- moon.pack bytes (rollback, undo)
--
-- An entity is a plain table: id, prefab, x, y and its components. Everything it saves, sends and
-- snapshots is that data; behavior comes back from the prefab (a metatable) when it is loaded.
-- Fields whose name starts with "_" are runtime-only (never saved, synced or hashed).
-- Prefab and system files are picked up by moon.app from entities/*.lua and systems/*.lua.

local pack = moon.pack

local M = { prefabs = {}, components = {}, systems = {}, layers = { "back", "world", "front" } }

-- ------------------------------------------------------------------ registries

---Declare a component: default values (copied into every entity that has it) and flags:
---save (default true), sync (send over the network), predict (owner predicts it), sync_once
---(sent once, then only when the entity is re-sent).
function M.component(name, defaults, flags)
  flags = flags or {}
  M.components[name] = {
    name = name, defaults = defaults or {},
    save = flags.save ~= false and not flags.transient,
    sync = flags.sync and not flags.transient or false,
    predict = flags.predict or false,
    sync_once = flags.sync_once or false,
  }
  return M.components[name]
end

local function merge_into(dst, src)
  for k, v in pairs(src) do
    if type(v) == "table" and type(dst[k]) == "table" and not v[1] then
      merge_into(dst[k], v)
    else
      dst[k] = type(v) == "table" and pack.copy(v) or v
    end
  end
  return dst
end

local Entity = {}
M.Entity = Entity

---Prefab fields that describe the prefab rather than each entity (kept out of entity data):
---rpc tables of functions, netplay settings.
M.static_fields = { rpc = true, rpc_public = true, sync = true, net = true, net_always = true }

local function resolve(name, seen)
  local def = M.prefabs[name]
  if not def then error("world: unknown prefab '" .. tostring(name) .. "'", 3) end
  if def._resolved then return def._resolved end
  seen = seen or {}
  if seen[name] then error("world: prefab '" .. name .. "' extends itself", 3) end
  seen[name] = true
  local methods, defaults, tags = {}, {}, {}
  if def.extends then
    local parent = resolve(def.extends, seen)
    for k, v in pairs(parent.methods) do methods[k] = v end
    merge_into(defaults, parent.defaults)
    for t in pairs(parent.tags) do tags[t] = true end
  end
  for k, v in pairs(def) do
    if k == "extends" or k == "_resolved" then
      -- skip
    elseif k == "tags" then
      for _, t in ipairs(v) do tags[t] = true end
    elseif type(v) == "function" or M.static_fields[k] then
      methods[k] = v -- behaviour and per-prefab settings: shared, not copied into entities
    else
      local comp = M.components[k]
      if comp and (v == true or type(v) == "table") then
        defaults[k] = merge_into(pack.copy(comp.defaults), v == true and {} or v)
      else
        defaults[k] = type(v) == "table" and pack.copy(v) or v
      end
    end
  end
  tags[name] = true -- a prefab's name (and, through extends, its ancestors' names) works as a tag
  methods.__index = function(e, k)
    local m = methods[k]
    if m ~= nil then return m end
    if k == "world" then return rawget(e, "_world") end
    return Entity[k]
  end
  local r = { name = name, methods = methods, defaults = defaults, tags = tags, mt = methods }
  def._resolved = r
  return r
end

---Register a prefab (a table of defaults and functions). Returns the definition.
function M.prefab(name, def)
  def = def or {}
  M.prefabs[name] = def
  -- a redefinition (hot reload) invalidates every resolved prefab (children inherit from it)
  for _, d in pairs(M.prefabs) do d._resolved = nil end
  return def
end

---Register a system for every world: def = { components = { "vel" }, tag = "enemy", order = 0,
---side = "both"|"client"|"server", update = fn(e, dt, world), pre = fn(world, dt), post = fn(world, dt) }.
function M.system(name, def)
  def.name = name
  def.order = def.order or 0
  for i, s in ipairs(M.systems) do
    if s.name == name then
      M.systems[i] = def
      table.sort(M.systems, function(a, b) return a.order < b.order end)
      return def
    end
  end
  M.systems[#M.systems + 1] = def
  table.sort(M.systems, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    return a.name < b.name
  end)
  return def
end

-- which side this VM plays: "both" (single player), "client" or "server"
M.side = "both"

-- ------------------------------------------------------------------ entity methods

function Entity:alive() return not self._dead end
function Entity:is(tag)
  local r = M.prefabs[self.prefab] and resolve(self.prefab)
  return (r and r.tags[tag]) or (self.tags ~= nil and self.tags[tag] == true) or false
end
function Entity:has(comp) return self[comp] ~= nil end

---Every tag of the entity (prefab tags and e.tags), sorted.
function Entity:tag_list()
  local set = {}
  local r = M.prefabs[self.prefab] and resolve(self.prefab)
  if r then for t in pairs(r.tags) do set[t] = true end end
  for t, on in pairs(self.tags or {}) do if on then set[t] = true end end
  local out = {}
  for t in pairs(set) do out[#out + 1] = t end
  table.sort(out)
  return out
end

---Add a component (defaults from moon.component merged with `value`).
function Entity:add(comp, value)
  local c = M.components[comp]
  local v = value
  if c then v = merge_into(pack.copy(c.defaults), value or {}) end
  self[comp] = v == nil and true or v
  if self._world then self._world:_refresh(self) end
  return self
end

function Entity:remove(comp)
  self[comp] = nil
  if self._world then self._world:_refresh(self) end
  return self
end

---Destroy the entity at the end of the current tick (on_destroy runs then).
function Entity:kill()
  if self._dead then return end
  self._dead = true
  if self._world then self._world:_queue_kill(self) end
end

---Call on_<event>(self, ...) on the prefab, then world listeners W:on(event, fn).
function Entity:emit(event, ...)
  local h = self["on_" .. event]
  local r
  if h then r = h(self, ...) end
  if self._world then self._world:_dispatch(event, self, ...) end
  return r
end

---Lose health (needs a health component): fires on_damage(amount, source); at 0, on_death and kill.
function Entity:damage(amount, source)
  local h = self.health
  if not h or self._dead then return false end
  if self:emit("damage", amount, source) == false then return false end
  h.hp = math.max(0, h.hp - amount)
  if h.hp <= 0 then
    self:emit("death", source)
    self:kill()
  end
  return true
end

function Entity:heal(amount)
  local h = self.health
  if not h then return end
  h.hp = math.min(h.max or h.hp + amount, h.hp + amount)
end

---Move with collision when the entity has a body (fires on_collide(other, hit) / on_trigger(other)),
---or just translate. Returns the hits.
function Entity:move(dx, dy)
  local w = self._world
  if not (w and self.body and self._body) then
    self.x, self.y = self.x + dx, self.y + dy
    return nil
  end
  local nx, ny, hits = w.physics:move(self._body, dx, dy)
  local b = self.body
  self.x, self.y = nx - b.ox, ny - b.oy
  if hits then
    for _, hit in ipairs(hits) do
      local other = hit.data and w.by_id[hit.data] or nil
      if hit.kind == "trigger" then
        self:emit("trigger", other, hit)
        if other then other:emit("enter", self, hit) end
      else
        self:emit("collide", other, hit)
      end
    end
  end
  return hits
end

function Entity:grounded()
  local w = self._world
  return w and self._body and w.physics:grounded(self._body) or false
end

---Teleport (no collision).
function Entity:set_pos(x, y)
  self.x, self.y = x, y
  local w = self._world
  if w and self._body then
    local b = self.body
    w.physics:set_rect(self._body, x + b.ox, y + b.oy)
  end
end

function Entity:distance(other)
  local dx, dy = other.x - self.x, other.y - self.y
  return math.sqrt(dx * dx + dy * dy)
end

---Play an animation of the anim component (restart = true to restart the same one).
function Entity:play(name, restart)
  local a = self.anim
  if not a then return end
  if a.play == name and not restart and not a.done then return end
  a.play, a.index, a.t, a.done, a.dir = name, 1, 0, false, 1
end

-- ------------------------------------------------------------------ world

local World = {}
World.__index = World
M.World = World

---Create a world. opts: gravity (pixels/s^2 for entities with vel), cell_size (physics hash),
---layers (draw order, default { "back", "world", "front" }), ysort (sort the "world" layer by y).
function M.new(opts)
  opts = opts or {}
  local w = setmetatable({
    entities = {}, by_id = {}, next_id = 1, queries = {}, to_kill = {},
    gravity = opts.gravity or 0, ysort = opts.ysort ~= false,
    layers = opts.layers or M.layers, listeners = {}, tick = 0,
    cell_size = opts.cell_size or 64, updating = 0, systems = opts.systems,
  }, World)
  w.layer_index = {}
  for i, l in ipairs(w.layers) do w.layer_index[l] = i end
  return w
end

function World:_physics()
  if not self.physics then self.physics = moon.physics.world({ cell_size = self.cell_size }) end
  return self.physics
end

local function matches(e, q)
  for i = 1, #q.components do
    if e[q.components[i]] == nil then return false end
  end
  if q.tag and not e:is(q.tag) then return false end
  return true
end

function World:_refresh(e)
  local alive = self.by_id[e.id] == e and not e._dead
  for _, q in pairs(self.queries) do
    local want = alive and matches(e, q)
    local pos = q.set[e]
    if want and not pos then
      q.list[#q.list + 1] = e
      q.set[e] = #q.list
    elseif not want and pos then
      table.remove(q.list, pos)
      q.set[e] = nil
      for i = pos, #q.list do q.set[q.list[i]] = i end
    end
  end
end

local function attach_body(w, e)
  local b = e.body
  if not b or e._body then return end
  b.w, b.h = b.w or 16, b.h or 16
  b.ox = b.ox or -b.w / 2
  b.oy = b.oy or -b.h
  e._body = w:_physics():add(e.x + b.ox, e.y + b.oy, b.w, b.h, {
    kind = b.kind or "actor", layer = b.layer, mask = b.mask, oneway = b.oneway, data = e.id,
  })
end

local function prepare(w, e)
  local r = resolve(e.prefab)
  setmetatable(e, r.mt)
  rawset(e, "_world", w)
  rawset(e, "world", nil)
  attach_body(w, e)
end

---Spawn a prefab with overrides (x, y and any fields). Returns the entity.
function World:spawn(prefab, props)
  local r = resolve(prefab)
  local e = pack.copy(r.defaults)
  e.prefab = prefab
  e.x, e.y = e.x or 0, e.y or 0
  if props then merge_into(e, props) end
  e.id = (props and props.id) or self.next_id
  if e.id >= self.next_id then self.next_id = e.id + 1 end
  self.entities[#self.entities + 1] = e
  self.by_id[e.id] = e
  prepare(self, e)
  self:_refresh(e)
  if e.on_spawn then e:on_spawn() end
  return e
end

function World:get(id) return self.by_id[id] end

function World:_queue_kill(e)
  self.to_kill[#self.to_kill + 1] = e
  if self.updating == 0 then self:flush() end
end

---Remove killed entities now (the world does this at the end of update).
function World:flush()
  if #self.to_kill == 0 then return end
  local dead = self.to_kill
  self.to_kill = {}
  for _, e in ipairs(dead) do
    if e.on_destroy then e:on_destroy() end
    if e._body and self.physics then self.physics:remove(e._body) end
    rawset(e, "_body", nil)
    self.by_id[e.id] = nil
    self:_refresh(e)
  end
  local j = 0
  local list = self.entities
  for i = 1, #list do
    local e = list[i]
    if self.by_id[e.id] == e then
      j = j + 1
      list[j] = e
    end
  end
  for i = j + 1, #list do list[i] = nil end
end

---Entities having all these components (cached list in spawn order; do not modify it).
function World:query(...)
  local comps = { ... }
  local key = table.concat(comps, ",")
  local q = self.queries[key]
  if not q then
    q = { components = comps, list = {}, set = {} }
    for _, e in ipairs(self.entities) do
      if not e._dead and matches(e, q) then
        q.list[#q.list + 1] = e
        q.set[e] = #q.list
      end
    end
    self.queries[key] = q
  end
  return q.list
end

---Entities with a tag (prefab tags or e.tags[tag] = true), in spawn order.
function World:tagged(tag)
  local key = "#" .. tag
  local q = self.queries[key]
  if not q then
    q = { components = {}, tag = tag, list = {}, set = {} }
    for _, e in ipairs(self.entities) do
      if not e._dead and e:is(tag) then
        q.list[#q.list + 1] = e
        q.set[e] = #q.list
      end
    end
    self.queries[key] = q
  end
  return q.list
end

---First live entity of a prefab (or with a tag, or matching a predicate).
function World:find(what)
  for _, e in ipairs(self.entities) do
    if not e._dead then
      if type(what) == "function" then
        if what(e) then return e end
      elseif e.prefab == what or e:is(what) then
        return e
      end
    end
  end
end

---Live entities within radius r of (x, y), nearest first; optional tag/prefab filter.
function World:near(x, y, r, what)
  local out = {}
  local r2 = r * r
  for _, e in ipairs(self.entities) do
    if not e._dead and (not what or e.prefab == what or e:is(what)) then
      local dx, dy = e.x - x, e.y - y
      local d2 = dx * dx + dy * dy
      if d2 <= r2 then out[#out + 1] = { e = e, d = d2 } end
    end
  end
  table.sort(out, function(a, b)
    if a.d ~= b.d then return a.d < b.d end
    return a.e.id < b.e.id
  end)
  for i, v in ipairs(out) do out[i] = v.e end
  return out
end

function World:count(what)
  if not what then return #self.entities end
  local n = 0
  for _, e in ipairs(self.entities) do
    if not e._dead and (e.prefab == what or e:is(what)) then n = n + 1 end
  end
  return n
end

---Listen to entity events in this world: fn(entity, ...). Returns a handle for W:off.
function World:on(event, fn)
  local l = self.listeners[event] or {}
  self.listeners[event] = l
  l[#l + 1] = fn
  return { event = event, fn = fn }
end

function World:off(h)
  local l = self.listeners[h.event]
  if not l then return end
  for i, f in ipairs(l) do
    if f == h.fn then table.remove(l, i) return end
  end
end

function World:_dispatch(event, e, ...)
  local l = self.listeners[event]
  if not l then return end
  for i = 1, #l do l[i](e, ...) end
end

-- ------------------------------------------------------------------ update

local function has_all(e, comps)
  for i = 1, #comps do
    if e[comps[i]] == nil then return false end
  end
  return true
end

local function run_system(w, s, dt)
  if s.side and s.side ~= "both" and M.side ~= "both" and s.side ~= M.side then return end
  if s.pre then s.pre(w, dt) end
  local fn = s.update
  if fn then
    local comps = s.components or {}
    local list = s.tag and w:tagged(s.tag) or w:query(table.unpack(comps))
    if #list > 0 then
      local snapshot = { table.unpack(list) }
      for i = 1, #snapshot do
        local e = snapshot[i]
        if not e._dead and (not s.tag or has_all(e, comps)) then fn(e, dt, w) end
      end
    end
  end
  if s.post then s.post(w, dt) end
end

local function anim_def(e)
  local a = e.anim
  local assets = moon.assets
  local def = assets and assets.anim_def(a.name or e.prefab)
  return def and def.anims[a.play], def
end

local function step_anim(e, dt)
  local a = e.anim
  if a.done or not a.play then return end
  local cur = anim_def(e)
  if not cur then return end
  a.t = (a.t or 0) + dt * (a.speed or 1)
  a.index, a.dir = a.index or 1, a.dir or 1
  while a.t >= cur.durations[a.index] do
    a.t = a.t - cur.durations[a.index]
    local nexti = a.index + a.dir
    if nexti > #cur.frames or nexti < 1 then
      if cur.pingpong then
        a.dir = -a.dir
        nexti = math.max(1, math.min(#cur.frames, a.index + a.dir))
      elseif cur.loop then
        nexti = 1
      else
        a.done = true
        e:emit("anim_done", a.play)
        if cur.next then e:play(cur.next) end
        return
      end
    end
    a.index = nexti
    local ev = cur.events[a.index]
    if ev then e:emit("anim_event", ev) end
  end
end

---Advance one tick: prefab update(e, dt), registered systems by order, lifetime, motion
---(vel + gravity, with collision for bodies), animations; killed entities are removed at the end.
function World:update(dt)
  if self.mirror then return self:_update_mirror(dt) end
  self.tick = self.tick + 1
  self.updating = self.updating + 1
  local prof = package.loaded["moon.prof"]
  if prof and not prof.on then prof = nil end
  -- prefab behavior
  local pt = prof and prof.begin("world: prefab update")
  local list = { table.unpack(self.entities) }
  for i = 1, #list do
    local e = list[i]
    if not e._dead and e.update then e:update(dt) end
  end
  if prof then prof.finish(pt) end
  for _, s in ipairs(self.systems or M.systems) do
    local st = prof and prof.begin("system: " .. s.name)
    run_system(self, s, dt)
    if prof then prof.finish(st) end
  end
  local bt = prof and prof.begin("world: motion/anim/lifetime")
  -- built-in components
  for i = 1, #list do
    local e = list[i]
    if not e._dead then
      local life = e.lifetime
      if life then
        life = life - dt
        e.lifetime = life
        if life <= 0 then e:kill() end
      end
      local v = e.vel
      if v and not e._dead then
        local g = e.gravity or self.gravity
        if g ~= 0 then v.y = v.y + g * dt end
        if v.drag then
          local k = math.max(0, 1 - v.drag * dt)
          v.x, v.y = v.x * k, v.y * k
        end
        local hits = e:move(v.x * dt, v.y * dt)
        if hits and e.body then
          for _, h in ipairs(hits) do
            if h.kind ~= "trigger" then
              if h.ny ~= 0 and (h.ny < 0) == (v.y > 0) then v.y = 0 end
              if h.nx ~= 0 and (h.nx < 0) == (v.x > 0) then v.x = 0 end
            end
          end
        end
      end
      if e.anim and not e._dead then step_anim(e, dt) end
    end
  end
  if prof then prof.finish(bt) end
  self.updating = self.updating - 1
  if self.updating == 0 then self:flush() end
end

---A mirror of a server's world (moon.netplay): no game logic, only animations, lifetimes and
---systems marked side = "client".
function World:_update_mirror(dt)
  self.tick = self.tick + 1
  self.updating = self.updating + 1
  for _, s in ipairs(self.systems or M.systems) do
    if s.side == "client" then run_system(self, s, dt) end
  end
  for _, e in ipairs({ table.unpack(self.entities) }) do
    if not e._dead and e.anim then step_anim(e, dt) end
  end
  self.updating = self.updating - 1
  if self.updating == 0 then self:flush() end
end

-- ------------------------------------------------------------------ drawing

-- Entity data is read with rawget here: a missing field on an entity goes through the prefab's
-- __index function, which is too slow for thousands of entities every frame. Shapes leave their
-- color set ("tinted"); the next entity that expects white resets it, so runs of shapes cost one
-- color change each instead of two.
local tinted = false

local function untint(g)
  if tinted then
    g.set_color(0xffffffff)
    tinted = false
  end
end

local function draw_entity(e, custom)
  local g = moon.gfx
  if custom then
    untint(g)
    return custom(e)
  end
  local assets = moon.assets
  local scale = rawget(e, "scale") or 1
  local sx, sy = scale * (rawget(e, "flip") and -1 or 1), scale
  local color = rawget(e, "color")
  local angle = rawget(e, "angle") or 0
  local anim = rawget(e, "anim")
  if anim and assets then
    local cur, def = anim_def(e)
    if cur and def then
      local frame = cur.frames[anim.index or 1]
      local f = def.sheet.frames[frame]
      if f then
        local ox, oy = (anim.ox or def.ox or (def.sheet.fw or f.w) / 2), (anim.oy or def.oy or def.sheet.fh or f.h)
        if color then g.set_color(color) tinted = true else untint(g) end
        def.sheet:draw(frame, e.x, e.y, angle, sx, sy, ox, oy)
        return
      end
    end
  end
  local sp = rawget(e, "sprite")
  if sp and assets then
    local key = type(sp) == "table" and sp[1] or sp
    local img = assets.image(key)
    local w, h = img:size()
    local ox = type(sp) == "table" and sp.ox or w / 2
    local oy = type(sp) == "table" and sp.oy or h
    if color then g.set_color(color) tinted = true else untint(g) end
    g.draw(img, e.x, e.y, angle, sx, sy, ox, oy)
    return
  end
  local shape = rawget(e, "shape")
  if shape then
    g.set_color(shape.color or color or 0xffffffff)
    tinted = true
    local mode = shape.line and "line" or "fill"
    if shape.r then
      g.circle(mode, e.x, e.y - (shape.lift or shape.r), shape.r)
    else
      local w, h = shape.w or 16, shape.h or 16
      g.rect(mode, e.x - w / 2, e.y - h, w, h)
    end
  end
end

---Draw every entity with draw()/anim/sprite/shape, by layer, z, then y (ysort), then id.
function World:draw()
  -- Frame coherence: start from last frame's order (new entities appended) and insertion-sort it,
  -- which is linear while little changes; a big reshuffle falls back to table.sort. Sort keys are
  -- computed once per entity into parallel arrays.
  local li = self.layer_index
  local world_layer = li.world or 2
  local ysort = self.ysort
  local stamp = (self._draw_stamp or 0) + 1
  self._draw_stamp = stamp
  local list, fns, kl, kz, ky, kid = {}, {}, {}, {}, {}, {}
  local n = 0
  local function take(e)
    if rawget(e, "_dead") or rawget(e, "hidden") or rawget(e, "_drawn") == stamp then return end
    local mt = getmetatable(e)
    local custom = mt and rawget(mt, "draw")
    if custom or rawget(e, "anim") or rawget(e, "sprite") or rawget(e, "shape") then
      rawset(e, "_drawn", stamp)
      n = n + 1
      list[n], fns[n] = e, custom or false
      kl[n] = li[rawget(e, "layer") or "world"] or 2
      kz[n] = rawget(e, "z") or 0
      ky[n] = rawget(e, "y") or 0
      kid[n] = rawget(e, "id") or 0
    end
  end
  for _, e in ipairs(self._draw_prev or {}) do take(e) end
  for _, e in ipairs(self.entities) do take(e) end

  local function less(a, b)
    local la, lb = kl[a], kl[b]
    if la ~= lb then return la < lb end
    local za, zb = kz[a], kz[b]
    if za ~= zb then return za < zb end
    if ysort and la == world_layer and ky[a] ~= ky[b] then return ky[a] < ky[b] end
    return kid[a] < kid[b]
  end
  local order = {}
  for i = 1, n do order[i] = i end
  -- insertion sort with a budget of moves
  local budget, moves, ok = n * 4 + 64, 0, true
  for i = 2, n do
    local v = order[i]
    local j = i - 1
    while j >= 1 and less(v, order[j]) do
      order[j + 1] = order[j]
      j = j - 1
      moves = moves + 1
    end
    order[j + 1] = v
    if moves > budget then
      ok = false
      break
    end
  end
  if not ok then
    for i = 1, n do order[i] = i end
    table.sort(order, less)
  end

  local sorted = {}
  tinted = false
  for i = 1, n do
    local k = order[i]
    sorted[i] = list[k]
    draw_entity(list[k], fns[k] or nil)
  end
  untint(moon.gfx)
  self._draw_prev = sorted
end

---Outline bodies and entity anchors (F3 debug view).
function World:debug_draw()
  if self.physics then self.physics:debug_draw() end
  local g = moon.gfx
  g.set_color(0xff00ffff)
  for _, e in ipairs(self.entities) do
    g.line(e.x - 2, e.y, e.x + 2, e.y)
    g.line(e.x, e.y - 2, e.x, e.y + 2)
  end
  g.set_color("white")
end

-- ------------------------------------------------------------------ persistence

-- plain data of one entity (runtime-only "_" fields and non-saved components left out)
local function entity_data(e, filter)
  local out = {}
  for k, v in pairs(e) do
    if type(k) == "string" and k:sub(1, 1) ~= "_" and type(v) ~= "function" then
      local c = M.components[k]
      if not (c and filter and not c[filter]) then out[k] = v end
    end
  end
  return out
end
M.entity_data = entity_data

---All saved data of the world as plain tables (for moon.save / moon.pack).
function World:save()
  local list = {}
  for _, e in ipairs(self.entities) do
    if not e._dead and not e.transient then list[#list + 1] = entity_data(e, "save") end
  end
  return { next_id = self.next_id, tick = self.tick, entities = pack.copy(list) }
end

---Replace the world's entities with saved data (on_load(e) runs instead of on_spawn).
function World:load(data)
  self:clear()
  self.next_id = data.next_id or 1
  self.tick = data.tick or 0
  for _, d in ipairs(data.entities or {}) do
    local e = pack.copy(d)
    self.entities[#self.entities + 1] = e
    self.by_id[e.id] = e
    prepare(self, e)
    if e.id >= self.next_id then self.next_id = e.id + 1 end
  end
  for _, e in ipairs(self.entities) do
    self:_refresh(e)
    if e.on_load then e:on_load() end
  end
end

---Every entity (saved or not) as moon.pack bytes: restore() brings the world back exactly.
function World:snapshot()
  local list = {}
  for i, e in ipairs(self.entities) do list[i] = entity_data(e) end
  return pack.encode({ next_id = self.next_id, tick = self.tick, entities = list }, { skip = true })
end

function World:restore(bytes)
  local data = pack.decode(bytes)
  self:clear()
  self.next_id, self.tick = data.next_id, data.tick
  for _, e in ipairs(data.entities) do
    self.entities[#self.entities + 1] = e
    self.by_id[e.id] = e
    prepare(self, e)
  end
  for _, e in ipairs(self.entities) do self:_refresh(e) end
end

---Stable hash of the whole world state (replays, desync checks).
function World:hash()
  local list = {}
  for i, e in ipairs(self.entities) do list[i] = entity_data(e) end
  return pack.hash({ self.next_id, self.tick, list }, { skip = true })
end

---Remove every entity (no on_destroy). Level collision tiles stay.
function World:clear()
  for _, e in ipairs(self.entities) do
    e._dead = true
    if e._body and self.physics then self.physics:remove(e._body) end
    rawset(e, "_body", nil)
  end
  self.entities, self.by_id, self.queries, self.to_kill = {}, {}, {}, {}
end

return M
