-- moon.tween — animate numeric fields of any table over time.
--
--   moon.tween.to(player, 0.3, { x = 100, alpha = 0 }, { ease = "out_cubic", delay = 0.1,
--                 on_done = function() ... end })
--   local t = moon.tween.to(cam, 1, { zoom = 2 }); t:cancel()
--   moon.tween.ease.out_back(0.5)           -- easing functions are plain functions
--
-- The default group is updated every tick by the engine; moon.tween.new() makes private groups.

local ease = {}
local pi, sin, cos, sqrt, pow = math.pi, math.sin, math.cos, math.sqrt, function(a, b) return a ^ b end

ease.linear = function(t) return t end
local function make(name, f)
  ease["in_" .. name] = f
  ease["out_" .. name] = function(t) return 1 - f(1 - t) end
  ease["in_out_" .. name] = function(t)
    if t < 0.5 then return f(t * 2) / 2 end
    return 1 - f((1 - t) * 2) / 2
  end
end
make("quad", function(t) return t * t end)
make("cubic", function(t) return t * t * t end)
make("quart", function(t) return t * t * t * t end)
make("quint", function(t) return t * t * t * t * t end)
make("sine", function(t) return 1 - cos(t * pi / 2) end)
make("expo", function(t) return t == 0 and 0 or pow(2, 10 * (t - 1)) end)
make("circ", function(t) return 1 - sqrt(1 - t * t) end)
make("back", function(t) return t * t * (2.70158 * t - 1.70158) end)
make("elastic", function(t)
  if t == 0 or t == 1 then return t end
  return -pow(2, 10 * (t - 1)) * sin((t - 1.075) * (2 * pi) / 0.3)
end)
make("bounce", function(t)
  t = 1 - t
  local v
  if t < 1 / 2.75 then
    v = 7.5625 * t * t
  elseif t < 2 / 2.75 then
    t = t - 1.5 / 2.75
    v = 7.5625 * t * t + 0.75
  elseif t < 2.5 / 2.75 then
    t = t - 2.25 / 2.75
    v = 7.5625 * t * t + 0.9375
  else
    t = t - 2.625 / 2.75
    v = 7.5625 * t * t + 0.984375
  end
  return 1 - v
end)

local Tween = {}
Tween.__index = Tween

function Tween:cancel() self.dead = true end
function Tween:finish()
  for k, v in pairs(self.to) do self.target[k] = v end
  self.dead = true
  if self.on_done then self.on_done(self.target) end
end
function Tween:progress() return math.min(1, math.max(0, self.t / self.duration)) end

local Group = {}
Group.__index = Group

local function new()
  return setmetatable({ items = {} }, Group)
end

---Tween fields of `target` to the values in `props` over `duration` seconds.
---opts: ease (name or function), delay, on_update(target, p), on_done(target), loop (count or true), yoyo.
function Group:to(target, duration, props, opts)
  opts = opts or {}
  local e = opts.ease or "out_quad"
  if type(e) == "string" then
    e = assert(ease[e], "unknown easing '" .. tostring(e) .. "'")
  end
  local tw = setmetatable({
    target = target, duration = math.max(duration, 1e-6), to = {}, from = nil, t = -(opts.delay or 0),
    ease = e, on_update = opts.on_update, on_done = opts.on_done, loop = opts.loop, yoyo = opts.yoyo,
  }, Tween)
  for k, v in pairs(props) do
    assert(type(v) == "number", "tween target '" .. tostring(k) .. "' must be a number")
    tw.to[k] = v
  end
  -- a new tween on the same fields replaces the old one
  for _, other in ipairs(self.items) do
    if other.target == target and not other.dead then
      for k in pairs(tw.to) do other.to[k] = nil end
    end
  end
  self.items[#self.items + 1] = tw
  return tw
end

---Tween from the given values to the current ones.
function Group:from(target, duration, props, opts)
  local dest = {}
  for k, v in pairs(props) do
    dest[k] = target[k]
    target[k] = v
  end
  return self:to(target, duration, dest, opts)
end

function Group:update(dt)
  local items = self.items
  local j = 0
  local n0 = #items
  for i = 1, n0 do
    local tw = items[i]
    if not tw.dead then
      tw.t = tw.t + dt
      if tw.t >= 0 then
        if not tw.from then
          tw.from = {}
          for k in pairs(tw.to) do tw.from[k] = tw.target[k] or 0 end
        end
        local p = math.min(1, tw.t / tw.duration)
        local e = tw.ease(p)
        for k, to in pairs(tw.to) do
          local from = tw.from[k]
          tw.target[k] = from + (to - from) * e
        end
        if tw.on_update then tw.on_update(tw.target, p) end
        if p >= 1 then
          local again = tw.loop == true or (type(tw.loop) == "number" and tw.loop > 1)
          if again then
            if type(tw.loop) == "number" then tw.loop = tw.loop - 1 end
            tw.t = 0
            if tw.yoyo then tw.from, tw.to = tw.to, tw.from else
              for k, v in pairs(tw.from) do tw.target[k] = v end
            end
          else
            tw.dead = true
            if tw.on_done then tw.on_done(tw.target) end
          end
        end
      end
    end
    if not tw.dead then
      j = j + 1
      items[j] = tw
    end
  end
  -- tweens added by callbacks were appended after n0; move them down, then trim
  local n = #items
  for i = n0 + 1, n do
    j = j + 1
    items[j] = items[i]
  end
  for i = j + 1, n do items[i] = nil end
end

function Group:cancel_all(target)
  for _, tw in ipairs(self.items) do
    if target == nil or tw.target == target then tw.dead = true end
  end
end

function Group:count() return #self.items end

local default = new()
local M = { new = new, ease = ease, Group = Group, default = default }
for _, k in ipairs({ "to", "from", "update", "cancel_all", "count" }) do
  M[k] = function(...) return default[k](default, ...) end
end
return M
