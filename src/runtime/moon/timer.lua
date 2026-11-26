-- moon.timer — delays, repeats and coroutine scripts, advanced by fixed ticks (deterministic).
--
--   moon.timer.after(1.5, function() spawn() end)
--   local h = moon.timer.every(0.2, shoot, 10)     -- 10 times
--   moon.timer.cancel(h)
--   moon.timer.script(function(wait)
--     wait(1); print("one second later")
--     wait.frames(3)
--     wait.until_(function() return door.open end)
--     local res = wait.await(moon.http.get, url)       -- callback-style call, straight-line code
--   end)
--
-- The default group is updated by the engine every tick. Create private groups with
-- moon.timer.new() (e.g. per scene) and call group:update(dt) yourself.

local Group = {}
Group.__index = Group

local function new()
  return setmetatable({ items = {}, adding = {}, updating = false, time = 0 }, Group)
end

local function add(self, t)
  if self.updating then
    self.adding[#self.adding + 1] = t
  else
    self.items[#self.items + 1] = t
  end
  return t
end

---Call fn once after `delay` seconds.
function Group:after(delay, fn)
  return add(self, { kind = "after", t = 0, delay = delay, fn = fn })
end

---Call fn every `interval` seconds, `count` times (forever when nil). fn may return false to stop.
function Group:every(interval, fn, count)
  assert(interval > 0, "interval must be > 0")
  return add(self, { kind = "every", t = 0, delay = interval, fn = fn, count = count })
end

---Call fn(dt, progress) every tick for `duration` seconds, then `after_fn`.
function Group:during(duration, fn, after_fn)
  return add(self, { kind = "during", t = 0, delay = duration, fn = fn, after = after_fn })
end

---Run a coroutine script. The function receives `wait`: wait(seconds), wait.frames(n), wait.until_(cond),
---wait.await(fn, ...) (calls fn(..., callback) and returns what the callback got).
function Group:script(fn, ...)
  local t = { kind = "script", t = 0, wait = 0, frames = 0 }
  local wait = setmetatable({
    frames = function(n)
      t.frames = n or 1
      coroutine.yield()
    end,
    until_ = function(cond)
      t.cond = cond
      coroutine.yield()
    end,
    -- call a callback-style function (callback last) and wait for its callback:
    --   local res = wait.await(moon.http.get, url)
    await = function(fn, ...)
      local res, done
      local args = table.pack(...)
      args.n = args.n + 1
      args[args.n] = function(...)
        res, done = table.pack(...), true
      end
      fn(table.unpack(args, 1, args.n))
      if not done then
        t.cond = function() return done end
        coroutine.yield()
      end
      return table.unpack(res, 1, res.n)
    end,
  }, {
    __call = function(_, seconds)
      t.wait = seconds or 0
      coroutine.yield()
    end,
  })
  local args = table.pack(...)
  t.co = coroutine.create(function() return fn(wait, table.unpack(args, 1, args.n)) end)
  return add(self, t)
end

function Group:cancel(h)
  if h then h.dead = true end
end

function Group:clear()
  for _, t in ipairs(self.items) do t.dead = true end
  self.items = {}
  self.adding = {}
end

local function resume(t)
  local ok, err = coroutine.resume(t.co)
  if not ok then
    t.dead = true
    error(debug.traceback(t.co, err), 0)
  end
  if coroutine.status(t.co) == "dead" then t.dead = true end
end

function Group:update(dt)
  self.time = self.time + dt
  self.updating = true
  local items = self.items
  for i = 1, #items do
    local t = items[i]
    if not t.dead then
      t.t = t.t + dt
      local kind = t.kind
      if kind == "after" then
        if t.t >= t.delay then
          t.dead = true
          t.fn()
        end
      elseif kind == "every" then
        while not t.dead and t.t >= t.delay do
          t.t = t.t - t.delay
          if t.fn() == false then t.dead = true end
          if t.count then
            t.count = t.count - 1
            if t.count <= 0 then t.dead = true end
          end
        end
      elseif kind == "during" then
        local p = math.min(1, t.t / t.delay)
        t.fn(dt, p)
        if p >= 1 then
          t.dead = true
          if t.after then t.after() end
        end
      elseif kind == "script" then
        if t.cond then
          if t.cond() then
            t.cond = nil
            resume(t)
          end
        elseif t.frames > 0 then
          t.frames = t.frames - 1
          if t.frames == 0 then resume(t) end
        elseif t.t >= t.wait then
          t.t = 0
          t.wait = 0
          resume(t)
        end
      end
    end
  end
  self.updating = false
  -- compact and append timers created during the update
  local j = 0
  for i = 1, #items do
    local t = items[i]
    if not t.dead then
      j = j + 1
      items[j] = t
    end
  end
  for i = j + 1, #items do items[i] = nil end
  for _, t in ipairs(self.adding) do items[#items + 1] = t end
  self.adding = {}
end

function Group:count()
  return #self.items + #self.adding
end

local default = new()
local M = { new = new, Group = Group, default = default }
for _, k in ipairs({ "after", "every", "during", "script", "cancel", "clear", "update", "count" }) do
  M[k] = function(...) return default[k](default, ...) end
end
return M
