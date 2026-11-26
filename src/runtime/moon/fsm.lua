-- moon.fsm — finite state machines for players, enemies, menus, game flow.
--
--   local fsm = moon.fsm.new(player, {
--     idle = { update = function(p, dt, m) if moving then m:go("run") end end },
--     run  = { enter = function(p, m) p.anim:play("run") end,
--              update = function(p, dt, m) if m.time > 2 then m:go("idle") end end },
--   }, "idle")
--   fsm:update(dt)        -- calls states[current].update(owner, dt, fsm)
--
-- Each state may define enter(owner, fsm, ...), exit(owner, fsm, next), update(owner, dt, fsm),
-- draw(owner, fsm) and any custom functions you call with fsm:call("name", ...).

local Fsm = {}
Fsm.__index = Fsm

local function new(owner, states, initial, ...)
  local self = setmetatable({ owner = owner, states = states, state = nil, prev = nil, time = 0, ticks = 0, history = {}, max_history = 16 }, Fsm)
  if initial then self:go(initial, ...) end
  return self
end

function Fsm:go(name, ...)
  local nxt = self.states[name]
  assert(nxt, "fsm: unknown state '" .. tostring(name) .. "'")
  local cur = self.state and self.states[self.state]
  if cur and cur.exit then cur.exit(self.owner, self, name) end
  self.prev = self.state
  self.state = name
  self.time = 0
  self.ticks = 0
  local h = self.history
  h[#h + 1] = name
  if #h > self.max_history then table.remove(h, 1) end
  if nxt.enter then nxt.enter(self.owner, self, ...) end
end

function Fsm:is(name) return self.state == name end

function Fsm:update(dt)
  self.time = self.time + dt
  self.ticks = self.ticks + 1
  local s = self.states[self.state]
  if s and s.update then s.update(self.owner, dt, self) end
end

function Fsm:draw(...)
  local s = self.states[self.state]
  if s and s.draw then s.draw(self.owner, self, ...) end
end

---Call a custom function of the current state, if it has one.
function Fsm:call(fn, ...)
  local s = self.states[self.state]
  if s and s[fn] then return s[fn](self.owner, self, ...) end
end

return { new = new, Fsm = Fsm }
