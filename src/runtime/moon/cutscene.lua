-- moon.cutscene — linear scripted sequences written as plain code (coroutines).
--
--   moon.cutscene.play(function(cs)
--     cs:letterbox(true)
--     cs:tween(cam, 1.0, { x = 300 })            -- waits for completion
--     cs:say(dialogue_runner, "intro")             -- waits until the dialogue ends
--     cs:parallel(function(c) c:tween(a, 1, { x = 10 }) end, function(c) c:wait(0.5) end)
--     cs:wait(0.5)
--     cs:letterbox(false)
--   end, { skippable = true, on_done = function() ... end })
--
-- Update with moon.cutscene.update(dt) is automatic (boot.lua calls it every tick),
-- draw the letterbox with moon.cutscene.draw() (or your own using cs.bars 0..1).

local tween_mod = require("moon.tween")

local M = { active = {}, bars = 0 }

local Cs = {}
Cs.__index = Cs

local function yield_until(cond)
  while not cond() do coroutine.yield() end
end

function Cs:wait(seconds)
  local t = 0
  yield_until(function()
    t = t + self.dt
    return t >= seconds or self.skipping
  end)
end

function Cs:wait_until(cond)
  yield_until(function() return self.skipping or cond() end)
end

---Tween and wait for it (finished instantly when skipping).
function Cs:tween(target, duration, props, opts)
  local done = false
  opts = opts or {}
  local user_done = opts.on_done
  opts.on_done = function(t)
    done = true
    if user_done then user_done(t) end
  end
  local tw = self.tweens:to(target, duration, props, opts)
  yield_until(function()
    if self.skipping and not done then tw:finish() end
    return done
  end)
end

---Run a dialogue runner from `node` and wait until it ends. The game draws/updates its box.
function Cs:say(runner, node)
  runner:start(node)
  yield_until(function()
    if self.skipping then runner:finish() end
    return runner.done
  end)
end

---Run several functions(cs) at once; continues when all finished.
function Cs:parallel(...)
  local subs = {}
  for i = 1, select("#", ...) do
    local f = select(i, ...)
    local sub = setmetatable({ dt = 0, tweens = self.tweens, parent = self }, Cs)
    sub.co = coroutine.create(function() f(sub) end)
    subs[#subs + 1] = sub
  end
  yield_until(function()
    local all = true
    for _, sub in ipairs(subs) do
      if coroutine.status(sub.co) ~= "dead" then
        sub.dt, sub.skipping = self.dt, self.skipping
        local ok, err = coroutine.resume(sub.co)
        if not ok then error(err, 0) end
        if coroutine.status(sub.co) ~= "dead" then all = false end
      end
    end
    return all
  end)
end

function Cs:letterbox(on, duration)
  self:tween(M, duration or 0.4, { bars = on and 1 or 0 }, { ease = "in_out_quad" })
end

---Call fn immediately (sugar for readability in scripts).
function Cs:run(fn, ...) return fn(...) end

---Start a cutscene. opts: skippable (default true), skip_action ("cancel"), on_done.
function M.play(fn, opts)
  opts = opts or {}
  local cs = setmetatable({ dt = 0, skippable = opts.skippable ~= false, skip_action = opts.skip_action or "cancel", on_done = opts.on_done, tweens = tween_mod.new() }, Cs)
  cs.co = coroutine.create(function() fn(cs) end)
  M.active[#M.active + 1] = cs
  return cs
end

function M.running() return #M.active > 0 end

function M.skip()
  for _, cs in ipairs(M.active) do if cs.skippable then cs.skipping = true end end
end

function M.update(dt)
  local i = 1
  while i <= #M.active do
    local cs = M.active[i]
    cs.dt = dt
    if cs.skippable and not cs.skipping then
      local ok, pressed = pcall(moon.input.pressed, cs.skip_action)
      if ok and pressed then cs.skipping = true end
    end
    cs.tweens:update(dt)
    local ok, err = coroutine.resume(cs.co)
    if not ok then
      table.remove(M.active, i)
      error(debug.traceback(cs.co, err), 0)
    end
    if coroutine.status(cs.co) == "dead" then
      table.remove(M.active, i)
      if cs.on_done then cs.on_done(cs.skipping) end
    else
      i = i + 1
    end
  end
end

---Draw cinematic bars (height = 12% of the screen at bars = 1).
function M.draw(color)
  if M.bars <= 0 then return end
  local g = moon.gfx
  local w, h = g.dimensions()
  local bh = math.floor(h * 0.12 * M.bars + 0.5)
  g.set_color(color or "black")
  g.rect("fill", 0, 0, w, bh)
  g.rect("fill", 0, h - bh, w, bh)
  g.set_color("white")
end

-- moon.cutscene.update(dt) is called every tick by boot.lua once this module is loaded.

return M
