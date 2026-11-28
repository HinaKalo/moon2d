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
--
-- Large worlds: moon.world.new({ chunk = 512, active_radius = 2 }) indexes entities natively
-- (moon.space) and only updates those near an anchor (entities with anchor = true, plus the points
-- of W:set_anchor_points, e.g. the camera). Far entities sleep: no update, systems, motion,
-- animation or lifetime; e.slept holds the tick they fell asleep, on_sleep(e) / on_wake(e, seconds)
-- run at the transitions, always_active = true opts out. W:near / W:in_rect use the index, and
-- W:draw only draws what is inside W.view (moon.app sets it from the camera). See docs/LARGE_WORLDS.md.

local pack = moon.pack

local M = {
  prefabs = {}, components = {}, systems = {}, layers = { "back", "world", "front" },
  prop_kinds = {}, -- name -> def (moon.world.prop_kind / props/*.lua)
  terrain_types = {}, -- name -> def (moon.world.terrain_type / terrain/*.lua)
}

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
M.static_fields = { rpc = true, rpc_public = true, sync = true, net = true, net_always = true, net_priority = true }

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

-- the default side of new worlds: "both" (single player), "client" or "server". Each world has
-- its own (W.side, from moon.world.new({ side = ... })): a listen server runs a server world and a
-- client mirror in one VM. Systems with side = "client" / "server" run only in worlds of that side.
M.side = "both"

---Register a prop kind (static world object stored natively by moon.props): def = {
---  sprite = "tree" (assets key; or image = moon.Image), frames = { {x, y, w, h, ox, oy}... },
---  variants = 3, scale, color, body = { w, h, ox, oy } (solid), hp = 3, id = 12 (stable number),
---  on_hit = fn(world, prop, amount, source), on_break = fn(world, prop, source) -> false keeps it,
---  becomes = "stump" (kind it turns into when broken), on_timer = fn(world, prop) (after W:prop_timer),
---  regrow = { after = 60, into = "tree" } (a kind that turns back into another after some seconds:
---  stumps, picked bushes; the timer starts when a prop becomes this kind through `becomes`),
---  ...any data your game reads through W:prop(id).def }.
---Kinds are numbered by `id`, else by sorted name; saves store the names, so adding kinds is safe.
function M.prop_kind(name, def)
  def = def or {}
  def.name = name
  M.prop_kinds[name] = def
  M._prop_ids = nil
  return def
end

-- name <-> number tables for the registered prop kinds
local function prop_ids()
  if M._prop_ids then return M._prop_ids, M._prop_names end
  local names = {}
  for name in pairs(M.prop_kinds) do names[#names + 1] = name end
  table.sort(names)
  local ids, by_num, used = {}, {}, {}
  for _, name in ipairs(names) do
    local id = M.prop_kinds[name].id
    if id then
      if used[id] then error("world: prop kinds '" .. used[id] .. "' and '" .. name .. "' share id " .. id, 3) end
      ids[name], by_num[id], used[id] = id, name, name
    end
  end
  local nextid = 1
  for _, name in ipairs(names) do
    if not ids[name] then
      while used[nextid] do nextid = nextid + 1 end
      ids[name], by_num[nextid], used[nextid] = nextid, name, name
    end
  end
  M._prop_ids, M._prop_names = ids, by_num
  return ids, by_num
end
M.prop_ids = prop_ids

---Register a terrain type (a ground value of moon.terrain): def = { id = 3 (stable cell value;
---else numbered by sorted name, 0 is "nothing"), sprite = "turf.grass" (assets key; or image),
---base = { {x, y}, ... } (variants), edges / corners (16 masks, or {x, y} of a 4x4 grid),
---frame = source tile size, priority (higher draws over lower), color (minimap), solid = true
---(blocks bodies), cost = 2 (path cost; solid = 0), ...game data read via W:terrain_def(cx, cy) }.
function M.terrain_type(name, def)
  def = def or {}
  def.name = name
  M.terrain_types[name] = def
  M._terrain_ids = nil
  return def
end

local function terrain_ids()
  if M._terrain_ids then return M._terrain_ids, M._terrain_names end
  local names = {}
  for name in pairs(M.terrain_types) do names[#names + 1] = name end
  table.sort(names)
  local ids, by_num, used = {}, {}, { [0] = "(none)" }
  for _, name in ipairs(names) do
    local id = M.terrain_types[name].id
    if id then
      if used[id] then error("world: terrain types '" .. used[id] .. "' and '" .. name .. "' share id " .. id, 3) end
      ids[name], by_num[id], used[id] = id, name, name
    end
  end
  local nextid = 1
  for _, name in ipairs(names) do
    if not ids[name] then
      while used[nextid] do nextid = nextid + 1 end
      ids[name], by_num[nextid], used[nextid] = nextid, name, name
    end
  end
  M._terrain_ids, M._terrain_names = ids, by_num
  return ids, by_num
end
M.terrain_ids = terrain_ids

-- ------------------------------------------------------------------ entity methods

function Entity:alive() return not self._dead end
function Entity:is(tag)
  local r = M.prefabs[self.prefab] and resolve(self.prefab)
  return (r and r.tags[tag]) or (self.tags ~= nil and self.tags[tag] == true) or false
end
function Entity:has(comp) return self[comp] ~= nil end
---Asleep in a chunked world (too far from every anchor to be updated).
function Entity:sleeping() return rawget(self, "slept") ~= nil end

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

---Take the entity out of the world without destroying it (a player logging off, a creature put
---away): at the end of the tick on_vanish(reason) runs instead of on_destroy.
function Entity:vanish(reason)
  if self._dead then return end
  rawset(self, "_vanish", reason or "vanish")
  self:kill()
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
  if w and w.space and not self._dead then w.space:update(self) end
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
---Large worlds: chunk (pixels; turns on the spatial index and sleeping), active_radius (chunks
---around each anchor that stay awake, default 2), index = true (spatial index without sleeping),
---index_cell (query bucket size, default 128), draw_margin (pixels around W.view still drawn).
---side = "both" | "client" | "server" (default moon.world.side): which systems run.
function M.new(opts)
  opts = opts or {}
  local w = setmetatable({
    entities = {}, by_id = {}, next_id = 1, queries = {}, to_kill = {},
    gravity = opts.gravity or 0, ysort = opts.ysort ~= false,
    layers = opts.layers or M.layers, listeners = {}, tick = 0,
    cell_size = opts.cell_size or 64, updating = 0, systems = opts.systems,
    draw_margin = opts.draw_margin or 96, side = opts.side or M.side,
  }, World)
  w.layer_index = {}
  for i, l in ipairs(w.layers) do w.layer_index[l] = i end
  if opts.chunk or opts.index then
    w.space = moon.space.new({
      cell = opts.index_cell or 128, chunk = opts.chunk or 512, radius = opts.active_radius or 2,
    })
    w.chunked = opts.chunk ~= nil
    w._active, w._woke, w._slept, w._n_active = {}, {}, {}, 0
  end
  return w
end

---Anchor positions besides anchor entities: { x1, y1, x2, y2, ... } (moon.app passes the camera).
function World:set_anchor_points(points)
  if self.space then self.space:set_points(points) end
end

---Whether a position is in an awake chunk (always true without chunks).
function World:is_active(x, y)
  if not self.chunked then return true end
  return self.space:is_active(x, y)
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
  if self.space then self.space:add(e) end
  if e.on_spawn then
    e:on_spawn()
    if self.space and not e._dead then self.space:update(e) end
  end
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
    local gone = rawget(e, "_vanish")
    if gone then
      if e.on_vanish then e:on_vanish(gone) end
      if self.on_vanished then self.on_vanished(e, gone) end
    elseif e.on_destroy then
      e:on_destroy()
    end
    if e._body and self.physics then self.physics:remove(e._body) end
    rawset(e, "_body", nil)
    if self.space then self.space:remove(e.id) end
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

local function filter_into(out, n, what)
  local j = 0
  for i = 1, n do
    local e = out[i]
    out[i] = nil
    if not e._dead and (not what or e.prefab == what or e:is(what)) then
      j = j + 1
      out[j] = e
    end
  end
  return out
end

---Live entities within radius r of (x, y), nearest first; optional tag/prefab filter.
function World:near(x, y, r, what)
  if self.space then
    local out = {}
    return filter_into(out, self.space:circle(x, y, r, out), what)
  end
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

---Live entities whose position is inside the rectangle, by id (spatial index when the world has
---one, else a scan); optional tag/prefab filter.
function World:in_rect(x, y, w, h, what)
  local out = {}
  if self.space then return filter_into(out, self.space:rect(x, y, w, h, out), what) end
  for _, e in ipairs(self.entities) do
    if not e._dead and e.x >= x and e.x < x + w and e.y >= y and e.y < y + h
      and (not what or e.prefab == what or e:is(what)) then
      out[#out + 1] = e
    end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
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

local EMPTY = {}

-- copy list[1..#list] into a scratch table (no allocation per tick, no Lua stack limit)
local function copy_into(dst, list)
  local n = #list
  for i = 1, n do dst[i] = list[i] end
  for i = n + 1, #dst do dst[i] = nil end
  return dst, n
end

local function side_ok(w, s)
  local side = w.side or M.side
  return not (s.side and s.side ~= "both" and side ~= "both" and s.side ~= side)
end

local function run_system(w, s, dt)
  if not side_ok(w, s) then return end
  if s.pre then s.pre(w, dt) end
  local fn = s.update
  if fn then
    local comps = s.components or EMPTY
    local list = s.tag and w:tagged(s.tag) or w:query(table.unpack(comps))
    if #list > 0 then
      local scratch = s._scratch or {}
      s._scratch = nil -- a system running inside itself gets its own copy
      local snapshot, n = copy_into(scratch, list)
      for i = 1, n do
        local e = snapshot[i]
        if not e._dead and (not s.tag or has_all(e, comps)) then fn(e, dt, w) end
      end
      for i = 1, n do snapshot[i] = nil end
      s._scratch = snapshot
    end
  end
  if s.post then s.post(w, dt) end
end

-- chunked worlds: systems see the awake entities only (in id order)
local function run_system_active(w, s, dt, list, n)
  if not side_ok(w, s) then return end
  if s.pre then s.pre(w, dt) end
  local fn = s.update
  if fn then
    local comps = s.components or EMPTY
    local tag = s.tag
    for i = 1, n do
      local e = list[i]
      if not e._dead and has_all(e, comps) and (not tag or e:is(tag)) then fn(e, dt, w) end
    end
  end
  if s.post then s.post(w, dt) end
end

-- the resolved animation set is cached on the entity (_adef, keyed by its name) so the asset
-- lookup does not build a string per entity per tick; moon.assets bumps its generation on reload
local function anim_def(e)
  local a = rawget(e, "anim")
  local assets = moon.assets
  if not assets then return nil end
  local name = a.name or e.prefab
  local def = rawget(e, "_adef")
  if def == nil or rawget(e, "_adef_name") ~= name or rawget(e, "_adef_gen") ~= assets.generation then
    def = assets.anim_def(name) or false
    rawset(e, "_adef", def)
    rawset(e, "_adef_name", name)
    rawset(e, "_adef_gen", assets.generation)
  end
  if not def then return nil end
  return def.anims[a.play], def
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

-- the built-in components of one entity: lifetime, motion (vel + gravity, collision), animation
local function step_builtin(w, e, dt)
  local life = e.lifetime
  if life then
    life = life - dt
    e.lifetime = life
    if life <= 0 then e:kill() end
  end
  local v = e.vel
  if v and not e._dead then
    local g = e.gravity or w.gravity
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

-- chunked worlds: decide who is awake, run the sleep/wake transitions; returns the awake list
function World:_step_activity(dt)
  local sp = self.space
  sp:sync(self._active, self._n_active)
  local na, nw, ns = sp:step(self._active, self._woke, self._slept)
  self._n_active = na
  local slept, woke = self._slept, self._woke
  for i = 1, ns do
    local e = slept[i]
    e.slept = self.tick
    if e.on_sleep then e:on_sleep() end
  end
  for i = 1, nw do
    local e = woke[i]
    local t = e.slept or self.tick
    e.slept = nil
    if e.on_wake then e:on_wake((self.tick - t) * dt) end
  end
  return self._active, na
end

---Advance one tick: prefab update(e, dt), registered systems by order, lifetime, motion
---(vel + gravity, with collision for bodies), animations; killed entities are removed at the end.
---Chunked worlds only run the awake entities, in id order.
function World:update(dt)
  if self.mirror then return self:_update_mirror(dt) end
  self.tick = self.tick + 1
  self.updating = self.updating + 1
  local prof = package.loaded["moon.prof"]
  if prof and not prof.on then prof = nil end
  local list, n
  local chunked = self.chunked
  local scratch
  self.dt = dt
  if chunked then
    local at = prof and prof.begin("world: activity")
    list, n = self:_step_activity(dt)
    if prof then prof.finish(at) end
  end
  if self._props then self:_step_props() end
  if not chunked then
    scratch = (self.updating == 1 and self._iter) or {}
    self._iter = nil
    list, n = copy_into(scratch, self.entities)
  end
  -- prefab behavior
  local pt = prof and prof.begin("world: prefab update")
  for i = 1, n do
    local e = list[i]
    if not e._dead and e.update then e:update(dt) end
  end
  if prof then prof.finish(pt) end
  for _, s in ipairs(self.systems or M.systems) do
    local st = prof and prof.begin("system: " .. s.name)
    if chunked then run_system_active(self, s, dt, list, n) else run_system(self, s, dt) end
    if prof then prof.finish(st) end
  end
  local bt = prof and prof.begin("world: motion/anim/lifetime")
  for i = 1, n do
    local e = list[i]
    if not e._dead then step_builtin(self, e, dt) end
  end
  if prof then prof.finish(bt) end
  if chunked then
    self.space:sync(list, n)
  else
    for i = 1, n do list[i] = nil end
    self._iter = scratch
    if self.space then self.space:sync(self.entities) end
  end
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
  local list, n = copy_into({}, self.entities)
  for i = 1, n do
    local e = list[i]
    if not e._dead and e.anim then step_anim(e, dt) end
  end
  if self.space then self.space:sync(self.entities) end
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
    local img = rawget(e, "_img")
    if not img or rawget(e, "_img_key") ~= key or rawget(e, "_img_gen") ~= assets.generation then
      img = assets.image(key)
      rawset(e, "_img", img)
      rawset(e, "_img_key", key)
      rawset(e, "_img_gen", assets.generation)
    end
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

---Draw every entity with draw()/anim/sprite/shape, by layer, z, then y (ysort), then id. With a
---spatial index and W.view = {x, y, w, h} (moon.app sets it from the camera), only entities within
---the view plus draw_margin are drawn; draw_always = true entities are always drawn.
function World:draw()
  -- Frame coherence: start from last frame's order (new entities appended) and insertion-sort it,
  -- which is linear while little changes; a big reshuffle falls back to table.sort. Sort keys are
  -- computed once per entity into parallel arrays, reused from frame to frame.
  local prof = package.loaded["moon.prof"]
  if prof and not prof.on then prof = nil end
  local zone = prof and prof.begin("world: draw")
  local li = self.layer_index
  local world_layer = li.world or 2
  local ysort = self.ysort
  local stamp = (self._draw_stamp or 0) + 1
  self._draw_stamp = stamp
  local buf = self._dbuf
  if not buf then
    buf = { list = {}, fns = {}, kl = {}, kz = {}, ky = {}, kid = {}, order = {}, vis = {} }
    self._dbuf = buf
  end
  local list, fns, kl, kz, ky, kid = buf.list, buf.fns, buf.kl, buf.kz, buf.ky, buf.kid
  local n = 0
  local source = self.entities
  local culled = false
  local view = self.view
  if self.space and view then
    local m = self.draw_margin
    local vis = buf.vis
    local nv = self.space:rect(view.x - m, view.y - m, view.w + m * 2, view.h + m * 2, vis, true)
    for i = 1, nv do rawset(vis[i], "_vstamp", stamp) end
    source, culled = vis, true
  end
  local function take(e)
    if rawget(e, "_dead") or rawget(e, "hidden") or rawget(e, "_drawn") == stamp then return end
    if culled and rawget(e, "_vstamp") ~= stamp then return end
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
  local prev = self._draw_prev
  if prev then for i = 1, #prev do take(prev[i]) end end
  for i = 1, #source do take(source[i]) end

  local function less(a, b)
    local la, lb = kl[a], kl[b]
    if la ~= lb then return la < lb end
    local za, zb = kz[a], kz[b]
    if za ~= zb then return za < zb end
    if ysort and la == world_layer and ky[a] ~= ky[b] then return ky[a] < ky[b] end
    return kid[a] < kid[b]
  end
  local order = buf.order
  for i = 1, n do order[i] = i end
  for i = n + 1, #order do order[i] = nil end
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

  local sorted = buf.sorted_spare or {}
  tinted = false
  local props = self._props
  local props_open = false
  local ter = self.terrain
  if ter then
    if view then ter:draw(view.x, view.y, view.w, view.h) else ter:draw(-1e9, -1e9, 2e9, 2e9) end
  end
  if props then
    if view then
      local m = self.draw_margin
      -- props hang above their feet: extend the view downwards by the margin only, upwards by more
      props:begin_draw(view.x - m, view.y - m, view.w + m * 2, view.h + m * 3)
    else
      props:begin_draw(-1e9, -1e9, 2e9, 2e9)
    end
    props_open = true
  end
  for i = 1, n do
    local k = order[i]
    sorted[i] = list[k]
    if props_open then
      local layer = kl[k]
      if layer == world_layer then
        untint(moon.gfx)
        if ysort then props:draw_until(ky[k]) else props:draw_rest() props_open = false end
      elseif layer > world_layer then
        props:draw_rest()
        props_open = false
      end
    end
    draw_entity(list[k], fns[k] or nil)
  end
  if props_open then props:draw_rest() end
  self.props_drawn = props and props:drawn() or 0
  for i = n + 1, #sorted do sorted[i] = nil end
  for i = 1, n do list[i] = nil end
  for i = n + 1, #list do list[i] = nil end
  untint(moon.gfx)
  buf.sorted_spare = prev
  self._draw_prev = sorted
  self.drawn = n
  if prof then prof.finish(zone) end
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

-- ------------------------------------------------------------------ props

local function resolve_image(def)
  local image = def.image
  if type(image) == "function" then image = image(def) end -- procedural art, made on first use
  if not image and def.sprite and moon.assets then image = moon.assets.image(def.sprite) end
  return image
end

-- frames of a prop kind relative to its own image
local function kind_frames(def, image)
  if def.frames then return def.frames end
  if not image then return nil end
  local iw, ih = image:size()
  if def.frame_size then
    -- a grid sheet: frame_size = { w, h }; frames left to right, top to bottom
    local frames = {}
    local fw, fh = def.frame_size[1], def.frame_size[2]
    for fy = 0, ih - fh, fh do
      for fx = 0, iw - fw, fw do frames[#frames + 1] = { x = fx, y = fy, w = fw, h = fh, ox = def.ox, oy = def.oy } end
    end
    return frames
  end
  return { { x = 0, y = 0, w = iw, h = ih, ox = def.ox, oy = def.oy } }
end

---Pack the images of these definitions into one atlas (moon.gfx.atlas) so they draw in one batch.
---Returns image -> {atlas, x, y} offsets, or nil when there is nothing to pack.
local function pack_images(defs)
  local imgs, index = {}, {}
  for _, d in ipairs(defs) do
    local img = d.image
    if img and not index[img] then
      imgs[#imgs + 1] = img
      index[img] = #imgs
    end
  end
  if #imgs < 2 or M.atlas == false then return nil end
  local atlas, rects = moon.gfx.atlas(imgs)
  local out = {}
  for img, i in pairs(index) do out[img] = { atlas = atlas, x = rects[i].x, y = rects[i].y } end
  return out
end
M.pack_images = pack_images

local function define_kinds(store)
  local ids = prop_ids()
  local list = {}
  for name, id in pairs(ids) do list[#list + 1] = { name = name, id = id } end
  table.sort(list, function(a, b) return a.id < b.id end)
  for _, k in ipairs(list) do
    k.def = M.prop_kinds[k.name]
    k.image = resolve_image(k.def)
    k.frames = kind_frames(k.def, k.image)
  end
  local packed = pack_images(list)
  for _, k in ipairs(list) do
    local image, frames = k.image, k.frames
    local at = packed and image and packed[image]
    if at then
      local moved = {}
      for i, f in ipairs(frames) do
        moved[i] = { x = f.x + at.x, y = f.y + at.y, w = f.w, h = f.h, ox = f.ox, oy = f.oy }
      end
      image, frames = at.atlas, moved
    end
    local def = k.def
    store:kind(k.id, {
      image = image, frames = frames, variants = def.variants, color = def.color, scale = def.scale,
      body = def.body, hp = def.hp,
    })
  end
end

---The world's prop store (moon.props), created on first use with every registered kind defined
---and solid props bound to the world's physics. Drawn and saved with the world.
function World:props()
  local store = self._props
  if store then return store end
  store = moon.props.new({ chunk = self.space and select(2, self.space:config()) or 512 })
  define_kinds(store)
  store:bind(self:_physics())
  if not self.chunked then store:activate_all() end
  self._props, self._props_sig = store, nil
  return store
end

---Re-read prop kinds (after hot reload or moon.world.prop_kind changes).
function World:refresh_prop_kinds()
  if self._props then define_kinds(self._props) end
end

local function kind_number(name)
  local id = prop_ids()[name]
  if not id then error("world: unknown prop kind '" .. tostring(name) .. "'", 3) end
  return id
end

---Place a prop: W:place("tree", x, y, { variant, stage, hp, data }). Returns its id.
function World:place(name, x, y, opts)
  return self:props():add(kind_number(name), x, y, opts)
end

---A prop as a table {id, kind, name, def, x, y, variant, stage, hp, data, due}, or nil.
function World:prop(id)
  local p = self:props():get(id)
  if not p then return nil end
  local _, names = prop_ids()
  p.name = names[p.kind]
  p.def = M.prop_kinds[p.name]
  return p
end

---Ids of props within r of (x, y), nearest first; optional kind name.
function World:props_near(x, y, r, name)
  return self:props():at(x, y, r, name and kind_number(name) or nil)
end

---The nearest prop within r (optionally of a kind), as W:prop(id) gives it.
function World:prop_near(x, y, r, name)
  local id = self:props_near(x, y, r, name)[1]
  return id and self:prop(id) or nil
end

function World:remove_prop(id) return self:props():remove(id) end

---Change prop fields (variant, stage, hp, data, x, y, kind = name).
function World:set_prop(id, fields)
  if fields.kind and type(fields.kind) == "string" then
    local f = {}
    for k, v in pairs(fields) do f[k] = v end
    f.kind = kind_number(fields.kind)
    fields = f
  end
  self:props():set(id, fields)
end

---Damage a prop: on_hit runs, and at 0 hp on_break; unless it returns false the prop is removed,
---or turned into def.becomes (hp reset). Returns the hp left (-1 for a stale id).
function World:hit_prop(id, amount, source)
  local store = self:props()
  local left = store:hit(id, amount or 1)
  if left < 0 then return left end
  local p = self:prop(id)
  local def = p.def or {}
  if def.on_hit then def.on_hit(self, p, amount or 1, source) end
  if left == 0 and store:has(id) then
    local keep = def.on_break and def.on_break(self, p, source)
    if keep ~= false and store:has(id) then
      if def.becomes then
        local nk = kind_number(def.becomes)
        local ndef = M.prop_kinds[def.becomes]
        store:set(id, { kind = nk, hp = ndef.hp or 1, stage = 0 })
        if ndef.regrow then self:prop_timer(id, ndef.regrow.after or 60) end
      else
        store:remove(id)
      end
    end
  end
  return left
end

---Run def.on_timer(world, prop) for this prop after `seconds` of world time (ticks are counted
---even while its chunk sleeps: regrowth, spoiling, fires burning out).
function World:prop_timer(id, seconds)
  local ticks = math.max(1, math.floor(seconds / (self.dt or 1 / 60) + 0.5))
  self:props():set(id, { due = self.tick + ticks })
end

-- once per tick: due timers, and physics bodies for the awake chunks
function World:_step_props()
  local store = self._props
  if not store then return end
  if self.chunked then
    local sig = self.space:signature()
    if sig ~= self._props_sig then
      self._props_sig = sig
      local chunks = self.space:active_chunks()
      if #chunks == 0 then store:activate_all() else store:activate(chunks) end
    end
  end
  local due = store:take_due(self.tick)
  if #due > 0 then
    local _, names = prop_ids()
    for _, id in ipairs(due) do
      local p = self:prop(id)
      local def = p and M.prop_kinds[names[p.kind]]
      if def and def.on_timer then
        def.on_timer(self, p)
      elseif def and def.regrow and def.regrow.into then
        local ndef = M.prop_kinds[def.regrow.into]
        store:set(id, { kind = kind_number(def.regrow.into), hp = ndef and ndef.hp or 1, stage = 0 })
        if ndef and ndef.regrow then self:prop_timer(id, ndef.regrow.after or 60) end
      end
    end
  end
end

-- ------------------------------------------------------------------ terrain

-- a frame spec moved by (dx, dy): a list of rects, or a {x, y} grid origin
local function offset_frames(spec, dx, dy)
  if spec == nil then return nil end
  if spec[1] == nil and spec.x then return { x = spec.x + dx, y = spec.y + dy } end
  local out = {}
  for i, f in ipairs(spec) do out[i] = { x = (f.x or 0) + dx, y = (f.y or 0) + dy, w = f.w, h = f.h } end
  return out
end

local function define_terrain_types(w)
  local t = w.terrain
  local ids = terrain_ids()
  local solid, costs = {}, {}
  local list = {}
  for name, id in pairs(ids) do list[#list + 1] = { name = name, id = id } end
  table.sort(list, function(a, b) return a.id < b.id end)
  for _, k in ipairs(list) do
    k.def = M.terrain_types[k.name]
    k.image = resolve_image(k.def)
  end
  local packed = pack_images(list)
  for _, k in ipairs(list) do
    local def, image, id = k.def, k.image, k.id
    if image then
      local base, edges, corners = def.base or { { x = 0, y = 0 } }, def.edges, def.corners
      local at = packed and packed[image]
      if at then
        image = at.atlas
        base, edges, corners = offset_frames(base, at.x, at.y), offset_frames(edges, at.x, at.y), offset_frames(corners, at.x, at.y)
      end
      t:type(id, { image = image, base = base, edges = edges, corners = corners,
        priority = def.priority, color = def.tint, frame = def.frame })
    end
    if def.solid then
      solid[#solid + 1] = id
      costs[id] = 0
    elseif def.cost then
      costs[id] = def.cost
    end
  end
  table.sort(solid)
  -- no solid type: an empty list would make every non-zero value solid
  if #solid == 0 then solid = { -1 } end
  t:collide(w:_physics(), { solid = solid, layer = 1 })
  t:pathing(w.grid, { costs = costs, default = 1, layer = 1 })
end

---Give the world a terrain (moon.terrain) of cols x rows cells: drawn under the entities, saved with
---the world, solid types block bodies and every type sets the cost of `W.grid` (moon.path, for AI).
---opts: cols, rows, tile (pixels, default 32), layers (extra data layers), fill = type name,
---topology ("square8" default).
function World:make_terrain(opts)
  local tile = opts.tile or 32
  local chunk_cells = opts.chunk or math.max(4, math.floor((self.space and select(2, self.space:config()) or 512) / tile))
  -- kept for saves: a loaded world rebuilds the same grid
  self._terrain_opts = { cols = opts.cols, rows = opts.rows, tile = tile, chunk = chunk_cells,
    layers = opts.layers or 1, x = opts.x or 0, y = opts.y or 0, topology = opts.topology or "square8" }
  self.terrain = moon.terrain.new({ cols = opts.cols, rows = opts.rows, tile = tile, chunk = chunk_cells,
    layers = opts.layers or 1, x = opts.x, y = opts.y })
  self.grid = moon.path.grid(opts.cols, opts.rows, { topology = opts.topology or "square8" })
  if opts.fill then self.terrain:fill(0, 0, opts.cols, opts.rows, self:terrain_id(opts.fill)) end
  define_terrain_types(self)
  return self.terrain
end

---Re-read terrain types (after hot reload or new moon.world.terrain_type calls).
function World:refresh_terrain_types()
  if self.terrain then define_terrain_types(self) end
end

---The cell value of a terrain type name.
function World:terrain_id(name)
  local id = terrain_ids()[name]
  if not id then error("world: unknown terrain type '" .. tostring(name) .. "'", 2) end
  return id
end

---Terrain type name and definition at a world position (nil outside or on empty cells), and the cell.
function World:terrain_at(x, y)
  if not self.terrain then return nil end
  local v, cx, cy = self.terrain:at(x, y)
  local _, names = terrain_ids()
  local name = names[v]
  return name, name and M.terrain_types[name], cx, cy
end

---Change a terrain cell by type name (collision, pathing and drawing follow).
function World:set_terrain(cx, cy, name, layer)
  self.terrain:set(cx, cy, name and self:terrain_id(name) or 0, layer)
end

local function load_terrain(w, saved_names, bytes)
  local t = w.terrain
  t:restore(bytes)
  if not saved_names then return end
  local ids = terrain_ids()
  local map, differs = {}, false
  for key, name in pairs(saved_names) do
    local num = tonumber(key)
    local now = ids[name] or num
    if now ~= num then differs = true end
    map[num] = now
  end
  if not differs then return end
  local cells = t:cells(1)
  for i = 1, #cells do
    local v = cells[i]
    if v ~= 0 and map[v] then cells[i] = map[v] end
  end
  t:load(cells, 1)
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

---Plain data of an entity (its saved fields), which then vanishes (on_vanish, not on_destroy):
---keep the data (a player's record) and bring the entity back later with unstash.
function World:stash(e, reason)
  if type(e) ~= "table" then e = self:get(e) end
  if not e or e._dead then return nil end
  local data = pack.copy(entity_data(e, "save"))
  e:vanish(reason or "stash")
  return data
end

---Bring back an entity from stash data: the same id when it is free, else a new one. Runs
---on_unstash(e) when the prefab has it, else on_load(e). Returns the entity.
function World:unstash(data)
  if type(data) ~= "table" or not data.prefab then return nil end
  local e = pack.copy(data)
  if not e.id or self.by_id[e.id] then e.id = self.next_id end
  if e.id >= self.next_id then self.next_id = e.id + 1 end
  self.entities[#self.entities + 1] = e
  self.by_id[e.id] = e
  prepare(self, e)
  self:_refresh(e)
  if self.space then self.space:add(e) end
  if e.on_unstash then e:on_unstash() elseif e.on_load then e:on_load() end
  return e
end

---All saved data of the world as plain tables (for moon.save / moon.pack).
function World:save()
  local list = {}
  for _, e in ipairs(self.entities) do
    if not e._dead and not e.transient then list[#list + 1] = entity_data(e, "save") end
  end
  local out = { next_id = self.next_id, tick = self.tick, entities = pack.copy(list) }
  if self._props then
    local _, names = prop_ids()
    out.props = { data = pack.base64(self._props:save()), kinds = pack.copy(names) }
  end
  if self.terrain then
    local _, tnames = terrain_ids()
    out.terrain = { data = pack.base64(self.terrain:save()), types = pack.copy(tnames), opts = pack.copy(self._terrain_opts) }
  end
  return out
end

-- props saved with another numbering of kinds: map their numbers to ours by name
local function load_props(w, saved, bytes)
  local store = w:props()
  store:load(bytes)
  local ids = prop_ids()
  local map, differs = {}, false
  for key, name in pairs(saved or {}) do
    local num = tonumber(key) -- JSON saves turn sparse integer keys into strings
    local now = ids[name]
    if now and now ~= num then differs = true end
    map[num] = now or num
  end
  if differs then store:remap(map) end
  w._props_sig = nil
  if not w.chunked then store:activate_all() end
end

---Replace the world's entities with saved data (on_load(e) runs instead of on_spawn).
function World:load(data)
  self:clear()
  self.next_id = data.next_id or 1
  self.tick = data.tick or 0
  if data.props then
    load_props(self, data.props.kinds, pack.unbase64(data.props.data))
  elseif self._props then
    self._props:clear()
  end
  if data.terrain then
    local o = data.terrain.opts
    local cur = self._terrain_opts
    local same = cur and o and cur.cols == o.cols and cur.rows == o.rows and cur.tile == o.tile and cur.layers == o.layers
    if not same then self:make_terrain(o) end
    load_terrain(self, data.terrain.types, pack.unbase64(data.terrain.data))
  end
  for _, d in ipairs(data.entities or {}) do
    local e = pack.copy(d)
    self.entities[#self.entities + 1] = e
    self.by_id[e.id] = e
    prepare(self, e)
    if e.id >= self.next_id then self.next_id = e.id + 1 end
  end
  for _, e in ipairs(self.entities) do
    self:_refresh(e)
    if self.space then self.space:add(e) end
    if e.on_load then e:on_load() end
  end
end

---Every entity (saved or not) as moon.pack bytes: restore() brings the world back exactly.
function World:snapshot()
  local list = {}
  for i, e in ipairs(self.entities) do list[i] = entity_data(e) end
  local props = self._props and self._props:save() or nil
  local terrain = self.terrain and self.terrain:save() or nil
  return pack.encode({ next_id = self.next_id, tick = self.tick, entities = list, props = props, terrain = terrain }, { skip = true })
end

function World:restore(bytes)
  local data = pack.decode(bytes)
  self:clear()
  self.next_id, self.tick = data.next_id, data.tick
  if data.props then
    load_props(self, nil, data.props)
  elseif self._props then
    self._props:clear()
  end
  if data.terrain and self.terrain then load_terrain(self, nil, data.terrain) end
  for _, e in ipairs(data.entities) do
    self.entities[#self.entities + 1] = e
    self.by_id[e.id] = e
    prepare(self, e)
  end
  for _, e in ipairs(self.entities) do
    self:_refresh(e)
    if self.space then self.space:add(e) end
  end
end

---Stable hash of the whole world state (replays, desync checks).
function World:hash()
  local list = {}
  for i, e in ipairs(self.entities) do list[i] = entity_data(e) end
  if self._props or self.terrain then
    return pack.hash({ self.next_id, self.tick, list, self._props and self._props:hash() or 0,
      self.terrain and self.terrain:hash() or 0 }, { skip = true })
  end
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
  if self.space then
    self.space:clear()
    self._n_active = 0
    for k in pairs(self._active) do self._active[k] = nil end
  end
  self._draw_prev = nil
end

return M
