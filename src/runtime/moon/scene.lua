-- moon.scene — a scene stack with transitions. A scene is a plain table of optional callbacks:
--   enter(prev, ...), exit(next), pause(), resume(), update(dt), draw(alpha)
-- and optional fields: draw_below = true (draw the scene under it, for pause menus/dialogs),
-- update_below = true (keep updating it too).
--
--   local Title = {}
--   function Title.update(dt) if moon.input.pressed("start") then moon.scene.switch(Game, { transition = "fade" }) end end
--   function Title.draw() moon.gfx.print("PRESS START", 100, 80) end
--   moon.scene.switch(Title)
--
-- Scenes are updated and drawn by the engine before moon.update / moon.draw.

local M = {}
local stack = {}
local trans = nil   -- active transition {kind, t, duration, phase, action, color}
local timer_mod = require("moon.timer")

M.stack = stack

local function top() return stack[#stack] end

local function call(scene, name, ...)
  if scene and scene[name] then return scene[name](...) end
end

local function do_switch(scene, ...)
  local prev = top()
  call(prev, "exit", scene)
  if prev then stack[#stack] = nil end
  stack[#stack + 1] = scene
  scene.timer = scene.timer or timer_mod.new()
  call(scene, "enter", prev, ...)
end

local function do_push(scene, ...)
  local prev = top()
  call(prev, "pause", scene)
  stack[#stack + 1] = scene
  scene.timer = scene.timer or timer_mod.new()
  call(scene, "enter", prev, ...)
end

local function do_pop(...)
  local s = top()
  if not s then return end
  call(s, "exit", stack[#stack - 1])
  stack[#stack] = nil
  call(top(), "resume", s, ...)
end

local function with_transition(opts, action)
  opts = opts or {}
  if not opts.transition or opts.transition == "none" then
    action()
    return
  end
  trans = {
    kind = opts.transition, t = 0, duration = opts.duration or 0.4, phase = "out",
    action = action, color = opts.color or 0x000000ff,
  }
end

---Replace the current scene. opts.transition: "fade" | "wipe" | "circle" | "none"; opts.duration.
function M.switch(scene, opts, ...)
  local args = table.pack(...)
  with_transition(opts, function() do_switch(scene, table.unpack(args, 1, args.n)) end)
end

---Push a scene on top (the one below is paused).
function M.push(scene, opts, ...)
  local args = table.pack(...)
  with_transition(opts, function() do_push(scene, table.unpack(args, 1, args.n)) end)
end

---Pop the top scene (the one below resumes).
function M.pop(opts, ...)
  local args = table.pack(...)
  with_transition(opts, function() do_pop(table.unpack(args, 1, args.n)) end)
end

function M.current() return top() end
function M.depth() return #stack end
function M.transitioning() return trans ~= nil end

function M.clear()
  while #stack > 0 do do_pop() end
end

function M.update(dt)
  if trans then
    trans.t = trans.t + dt
    local half = trans.duration / 2
    if trans.phase == "out" and trans.t >= half then
      trans.phase = "in"
      trans.t = 0
      trans.action()
    elseif trans.phase == "in" and trans.t >= half then
      trans = nil
    end
  end
  -- update the top scene, and scenes below while they request it
  local n = #stack
  local first = n
  while first > 1 and stack[first].update_below do first = first - 1 end
  for i = first, n do
    local s = stack[i]
    if s then
      if s.timer then s.timer:update(dt) end
      call(s, "update", dt)
    end
  end
end

local function draw_transition()
  if not trans then return end
  local g = moon.gfx
  local w, h = g.dimensions()
  local half = trans.duration / 2
  local p = math.min(1, trans.t / half)
  local cover = trans.phase == "out" and p or 1 - p   -- 0 = clear, 1 = fully covered
  local col = trans.color
  g.set_color(col)
  if trans.kind == "fade" then
    local r, gg, b = (col >> 24) & 255, (col >> 16) & 255, (col >> 8) & 255
    g.set_color(g.rgba(r / 255, gg / 255, b / 255, cover))
    g.rect("fill", 0, 0, w, h)
  elseif trans.kind == "wipe" then
    g.rect("fill", 0, 0, w * cover, h)
  elseif trans.kind == "circle" then
    -- iris: draw the four bands around a shrinking circle hole
    local maxr = math.sqrt(w * w + h * h) / 2
    local r = maxr * (1 - cover)
    local cx, cy = w / 2, h / 2
    g.rect("fill", 0, 0, w, cy - r)
    g.rect("fill", 0, cy + r, w, h - (cy + r))
    g.rect("fill", 0, cy - r, cx - r, r * 2)
    g.rect("fill", cx + r, cy - r, w - (cx + r), r * 2)
    -- corners of the square around the hole
    local steps = 24
    for i = 0, steps - 1 do
      local a1 = (i / steps) * math.pi * 2
      local a2 = ((i + 1) / steps) * math.pi * 2
      local x1, y1 = cx + math.cos(a1) * r, cy + math.sin(a1) * r
      local x2, y2 = cx + math.cos(a2) * r, cy + math.sin(a2) * r
      local function edge(x, y)
        local ex = x >= cx and cx + r or cx - r
        local ey = y >= cy and cy + r or cy - r
        return ex, ey
      end
      local ex1, ey1 = edge(x1, y1)
      g.triangle("fill", x1, y1, x2, y2, ex1, ey1)
    end
  end
  g.set_color("white")
end

function M.draw(alpha)
  local n = #stack
  local first = n
  while first > 1 and stack[first].draw_below do first = first - 1 end
  for i = first, n do
    local s = stack[i]
    if s then call(s, "draw", alpha) end
  end
  draw_transition()
end

return M
