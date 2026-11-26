-- moon.event — event buses. Handlers run in priority order (higher first), then insertion order.
--
--   local h = moon.event.on("player_hit", function(dmg) ... end)
--   moon.event.emit("player_hit", 3)
--   moon.event.off(h)
--
--   local bus = moon.event.new()     -- a private bus (per scene, per entity...)
--   bus:once("done", fn)

local Bus = {}
Bus.__index = Bus

local function new()
  return setmetatable({ handlers = {}, seq = 0, emitting = 0, dirty = {} }, Bus)
end

local function sort_list(list)
  table.sort(list, function(a, b)
    if a.priority ~= b.priority then return a.priority > b.priority end
    return a.seq < b.seq
  end)
end

---Subscribe. Returns a handle for :off().
function Bus:on(name, fn, priority)
  assert(type(fn) == "function", "event handler must be a function")
  self.seq = self.seq + 1
  local h = { name = name, fn = fn, priority = priority or 0, seq = self.seq, bus = self }
  local list = self.handlers[name]
  if not list then
    list = {}
    self.handlers[name] = list
  end
  list[#list + 1] = h
  sort_list(list)
  return h
end

---Subscribe for one call only.
function Bus:once(name, fn, priority)
  local h
  h = self:on(name, function(...)
    self:off(h)
    return fn(...)
  end, priority)
  return h
end

---Unsubscribe a handle (safe during emit).
function Bus:off(h)
  if not h then return end
  h.removed = true
  local list = self.handlers[h.name]
  if not list then return end
  if self.emitting > 0 then
    self.dirty[h.name] = true
    return
  end
  for i = #list, 1, -1 do
    if list[i] == h then table.remove(list, i) end
  end
end

---Call all handlers of `name`. A handler returning true stops propagation. Returns true if stopped.
function Bus:emit(name, ...)
  local list = self.handlers[name]
  if not list then return false end
  self.emitting = self.emitting + 1
  local stopped = false
  local n = #list
  for i = 1, n do
    local h = list[i]
    if h and not h.removed then
      if h.fn(...) == true then
        stopped = true
        break
      end
    end
  end
  self.emitting = self.emitting - 1
  if self.emitting == 0 and next(self.dirty) then
    for nm in pairs(self.dirty) do
      local l = self.handlers[nm]
      if l then
        for i = #l, 1, -1 do
          if l[i].removed then table.remove(l, i) end
        end
      end
    end
    self.dirty = {}
  end
  return stopped
end

---Remove all handlers (of one event, or all).
function Bus:clear(name)
  if name then self.handlers[name] = nil else self.handlers = {} end
end

---Number of handlers for an event.
function Bus:count(name)
  local l = self.handlers[name]
  return l and #l or 0
end

local default = new()

local M = { new = new, Bus = Bus, default = default }
function M.on(name, fn, priority) return default:on(name, fn, priority) end
function M.once(name, fn, priority) return default:once(name, fn, priority) end
function M.off(h) if h then h.bus:off(h) end end
function M.emit(name, ...) return default:emit(name, ...) end
function M.clear(name) default:clear(name) end
return M
