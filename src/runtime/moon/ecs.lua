-- moon.ecs — a small entity/component/system world. Entities are plain tables; components are
-- fields. Queries are cached and kept in sync when you add/remove components through the world.
--
--   local world = moon.ecs.world()
--   local e = world:spawn({ pos = { x = 0, y = 0 }, vel = { x = 10, y = 0 }, sprite = "hero" })
--   world:system("move", { "pos", "vel" }, function(e, dt)
--     e.pos.x = e.pos.x + e.vel.x * dt
--   end)
--   world:update(dt)              -- runs systems in registration order
--   for e in world:each("pos", "sprite") do draw(e) end
--   world:add(e, "hurt", { t = 0.2 }) ; world:remove(e, "hurt") ; world:destroy(e)

local World = {}
World.__index = World

local function new_world()
  return setmetatable({
    entities = {},      -- list (spawn order)
    index = {},         -- entity -> position in list
    queries = {},       -- key -> {components, list, set}
    systems = {},
    to_destroy = {},
    next_id = 1,
    updating = 0,
  }, World)
end

local function query_key(comps)
  local sorted = { table.unpack(comps) }
  table.sort(sorted)
  return table.concat(sorted, ",")
end

local function matches(e, comps)
  for i = 1, #comps do
    if e[comps[i]] == nil then return false end
  end
  return true
end

local function refresh(self, e)
  local alive = self.index[e] ~= nil and not e.dead
  for _, q in pairs(self.queries) do
    local want = alive and matches(e, q.components)
    local has = q.set[e]
    if want and not has then
      q.list[#q.list + 1] = e
      q.set[e] = #q.list
    elseif not want and has then
      -- swap-remove would reorder; keep spawn order for determinism
      table.remove(q.list, has)
      q.set[e] = nil
      for i = has, #q.list do q.set[q.list[i]] = i end
    end
  end
end

---Create an entity from a table of components. Returns the entity.
function World:spawn(e)
  e = e or {}
  e.id = e.id or self.next_id
  self.next_id = self.next_id + 1
  self.entities[#self.entities + 1] = e
  self.index[e] = #self.entities
  refresh(self, e)
  return e
end

---Set a component (use this instead of assigning, so queries update).
function World:add(e, name, value)
  e[name] = value == nil and true or value
  refresh(self, e)
  return e
end

function World:remove(e, name)
  e[name] = nil
  refresh(self, e)
  return e
end

---Destroy at the end of the current update (safe while iterating).
function World:destroy(e)
  if e.dead then return end
  e.dead = true
  self.to_destroy[#self.to_destroy + 1] = e
  if self.updating == 0 then self:flush() end
end

function World:flush()
  if #self.to_destroy == 0 then return end
  local dead = {}
  for _, e in ipairs(self.to_destroy) do dead[e] = true end
  self.to_destroy = {}
  local j = 0
  local list = self.entities
  for i = 1, #list do
    local e = list[i]
    if not dead[e] then
      j = j + 1
      list[j] = e
      self.index[e] = j
    else
      self.index[e] = nil
    end
  end
  for i = j + 1, #list do list[i] = nil end
  for _, q in pairs(self.queries) do
    local k = 0
    for i = 1, #q.list do
      local e = q.list[i]
      if dead[e] then
        q.set[e] = nil
      else
        k = k + 1
        q.list[k] = e
        q.set[e] = k
      end
    end
    for i = k + 1, #q.list do q.list[i] = nil end
  end
  for e in pairs(dead) do
    if e.on_destroy then e:on_destroy() end
  end
end

---Entities having all listed components (cached list, spawn order). Do not modify the list.
function World:query(...)
  local comps = { ... }
  local key = query_key(comps)
  local q = self.queries[key]
  if not q then
    q = { components = comps, list = {}, set = {} }
    for _, e in ipairs(self.entities) do
      if not e.dead and matches(e, comps) then
        q.list[#q.list + 1] = e
        q.set[e] = #q.list
      end
    end
    self.queries[key] = q
  end
  return q.list
end

---Iterator over matching entities (skips ones destroyed during iteration).
function World:each(...)
  local list = self:query(...)
  local snapshot = { table.unpack(list) }
  local i = 0
  return function()
    repeat
      i = i + 1
      local e = snapshot[i]
      if e == nil then return nil end
      if not e.dead then return e end
    until false
  end
end

function World:count(...)
  if select("#", ...) == 0 then return #self.entities end
  return #self:query(...)
end

---Register a system: fn(e, dt) runs for every entity with the components, in order of registration.
---Pass `opts.pre`/`opts.post` functions(dt) to run once before/after the entity loop.
function World:system(name, comps, fn, opts)
  local s = { name = name, components = comps, fn = fn, enabled = true, pre = opts and opts.pre, post = opts and opts.post }
  self.systems[#self.systems + 1] = s
  return s
end

function World:enable(name, on)
  for _, s in ipairs(self.systems) do
    if s.name == name then s.enabled = on ~= false end
  end
end

function World:update(dt)
  self.updating = self.updating + 1
  for _, s in ipairs(self.systems) do
    if s.enabled then
      if s.pre then s.pre(dt) end
      if s.fn then
        for e in self:each(table.unpack(s.components)) do s.fn(e, dt) end
      end
      if s.post then s.post(dt) end
    end
  end
  self.updating = self.updating - 1
  if self.updating == 0 then self:flush() end
end

function World:clear()
  for _, e in ipairs(self.entities) do e.dead = true end
  self.entities, self.index, self.queries, self.to_destroy = {}, {}, {}, {}
end

---First entity with a component equal to value (e.g. find("name", "boss")).
function World:find(comp, value)
  for _, e in ipairs(self.entities) do
    if not e.dead and e[comp] == value then return e end
  end
end

return { world = new_world, World = World }
