-- Crates — sokoban showing: moon.grid levels from strings, moon.undo command history, tweened
-- movement, saved progress (moon.save settings), scene transitions between levels.
local levels = require("levels")
local g, input = moon.gfx, moon.input

local TILE = 20
local L = {}           -- current level state
local Level = {}       -- the level scene (defined below)
local progress
local sfx = {}

local function load_level(i)
  local def = levels[i]
  local rows = {}
  for k = 1, #def do rows[k] = def[k] end
  local grid = moon.grid.from_strings(rows)
  L = { index = i, name = def.name, walls = moon.grid.new(grid.w, grid.h, false), goals = {}, crates = {}, moves = 0, pushes = 0, done = false, history = moon.undo.new() }
  for x, y, ch in grid:each() do
    if ch == "#" then L.walls:set(x, y, true) end
    if ch == "." or ch == "*" or ch == "+" then L.goals[#L.goals + 1] = { x = x, y = y } end
    if ch == "$" or ch == "*" then L.crates[#L.crates + 1] = { x = x, y = y, dx = x, dy = y } end
    if ch == "@" or ch == "+" then L.player = { x = x, y = y, dx = x, dy = y, face = 1 } end
  end
  L.w, L.h = grid.w, grid.h
  local W, H = g.dimensions()
  L.ox = math.floor((W - L.w * TILE) / 2)
  L.oy = math.floor((H - L.h * TILE) / 2) + 8
end

local function crate_at(x, y)
  for _, c in ipairs(L.crates) do if c.x == x and c.y == y then return c end end
end

local function is_goal(x, y)
  for _, gl in ipairs(L.goals) do if gl.x == x and gl.y == y then return true end end
  return false
end

local function solved()
  for _, c in ipairs(L.crates) do if not is_goal(c.x, c.y) then return false end end
  return true
end

-- every visual position eases toward its logical cell
local function slide(obj)
  moon.tween.to(obj, 0.08, { dx = obj.x, dy = obj.y }, { ease = "out_quad" })
end

local function try_move(dx, dy)
  if L.done then return end
  local p = L.player
  local nx, ny = p.x + dx, p.y + dy
  if dx ~= 0 then p.face = dx end
  if L.walls:get(nx, ny) then return end
  local crate = crate_at(nx, ny)
  if crate then
    local cx, cy = nx + dx, ny + dy
    if L.walls:get(cx, cy) or crate_at(cx, cy) then return end
    L.history:run({
      name = "push",
      redo = function() p.x, p.y, crate.x, crate.y = nx, ny, cx, cy; L.moves = L.moves + 1; L.pushes = L.pushes + 1 end,
      undo = function() p.x, p.y, crate.x, crate.y = nx - dx, ny - dy, nx, ny; L.moves = L.moves - 1; L.pushes = L.pushes - 1 end,
    })
    slide(crate)
    sfx.push:play({ pitch = is_goal(cx, cy) and 1.5 or 1 })
  else
    L.history:run({
      name = "walk",
      redo = function() p.x, p.y = nx, ny; L.moves = L.moves + 1 end,
      undo = function() p.x, p.y = nx - dx, ny - dy; L.moves = L.moves - 1 end,
    })
    sfx.step:play()
  end
  slide(p)
  if solved() then
    L.done = true
    sfx.win:play()
    progress.solved[tostring(L.index)] = math.min(progress.solved[tostring(L.index)] or math.huge, L.moves)
    moon.save.settings_write(progress)
    moon.timer.after(1.2, function()
      local nxt = L.index % #levels + 1
      moon.scene.switch(Level, { transition = "wipe", duration = 0.6 }, nxt)
    end)
  end
end

function Level.enter(_, index) load_level(index or 1) end

function Level.update()
  if input.pressed("up") then try_move(0, -1)
  elseif input.pressed("down") then try_move(0, 1)
  elseif input.pressed("left") then try_move(-1, 0)
  elseif input.pressed("right") then try_move(1, 0) end
  if input.pressed("undo") and not L.done then
    if L.history:undo() then
      for _, c in ipairs(L.crates) do slide(c) end
      slide(L.player)
      sfx.undo:play()
    end
  end
  if input.pressed("redo") and not L.done then
    if L.history:redo() then
      for _, c in ipairs(L.crates) do slide(c) end
      slide(L.player)
    end
  end
  if input.pressed("restart") then load_level(L.index) end
  if input.pressed("next") then moon.scene.switch(Level, { transition = "fade" }, L.index % #levels + 1) end
  if input.pressed("prev") then moon.scene.switch(Level, { transition = "fade" }, (L.index - 2) % #levels + 1) end
end

local function draw_tile(x, y)
  return L.ox + x * TILE, L.oy + y * TILE
end

function Level.draw()
  local W, H = g.dimensions()
  g.clear(0x1a1c2cff)
  -- floor and walls
  for y = 0, L.h - 1 do
    for x = 0, L.w - 1 do
      local sx, sy = draw_tile(x, y)
      if L.walls:get(x, y) then
        g.set_color(0x566c86ff)
        g.rect("fill", sx, sy, TILE, TILE)
        g.set_color(0x333c57ff)
        g.rect("fill", sx, sy + TILE - 4, TILE, 4)
        g.rect("line", sx + 0.5, sy + 0.5, TILE - 1, TILE - 1)
      else
        g.set_color(((x + y) % 2 == 0) and 0x29366fff or 0x2c3a75ff)
        g.rect("fill", sx, sy, TILE, TILE)
      end
    end
  end
  for _, gl in ipairs(L.goals) do
    local sx, sy = draw_tile(gl.x, gl.y)
    g.set_color(0xffcd75ff)
    g.circle("line", sx + TILE / 2, sy + TILE / 2, 5)
  end
  for _, c in ipairs(L.crates) do
    local sx, sy = draw_tile(c.dx, c.dy)
    local on = is_goal(c.x, c.y)
    g.set_color(on and 0x38b764ff or 0xef7d57ff)
    g.rect("fill", sx + 2, sy + 2, TILE - 4, TILE - 4, 2)
    g.set_color(on and 0x257179ff or 0xb13e53ff)
    g.rect("line", sx + 2.5, sy + 2.5, TILE - 5, TILE - 5, 2)
    g.line(sx + 4, sy + 4, sx + TILE - 4, sy + TILE - 4)
    g.line(sx + TILE - 4, sy + 4, sx + 4, sy + TILE - 4)
  end
  local p = L.player
  local sx, sy = draw_tile(p.dx, p.dy)
  local bob = math.abs(math.sin(moon.sys.time() * 6)) * 1.5
  g.set_color(0x41a6f6ff)
  g.rect("fill", sx + 5, sy + 6 - bob, TILE - 10, TILE - 9, 3)
  g.set_color(0xffcd75ff)
  g.circle("fill", sx + TILE / 2, sy + 6 - bob, 4)
  g.set_color(0x1a1c2cff)
  g.point(sx + TILE / 2 + p.face * 2, sy + 5 - bob)

  -- HUD
  g.set_color("white")
  g.print(("%d. %s"):format(L.index, L.name), 6, 4, { size = 10 })
  local best = progress.solved[tostring(L.index)]
  g.print(("moves %d  pushes %d%s"):format(L.moves, L.pushes, best and ("  best " .. best) or ""), 0, 4, { size = 10, align = "right", width = W - 6, color = 0x94b0c2ff })
  g.print("arrows move   Z undo   Y redo   R restart   N/P level", 0, H - 13, { size = 10, align = "center", width = W, color = 0x566c86ff })
  if L.done then
    g.print("SOLVED!", 0, H / 2 - 30, { size = 20, align = "center", width = W, color = 0xa7f070ff })
  end
end

function moon.load()
  input.bind("up", { "up", "w", "pad:dpup" })
  input.bind("down", { "down", "s", "pad:dpdown" })
  input.bind("left", { "left", "a", "pad:dpleft" })
  input.bind("right", { "right", "d", "pad:dpright" })
  input.bind("undo", { "z", "backspace", "pad:b" })
  input.bind("redo", { "y", "pad:y" })
  input.bind("restart", { "r", "pad:select" })
  input.bind("next", { "n" })
  input.bind("prev", { "p" })
  sfx.step = moon.audio.synth({ wave = "triangle", freq = 180, sustain = 0.01, decay = 0.04, volume = 0.2 })
  sfx.push = moon.audio.synth({ wave = "square", freq = 110, slide = 60, sustain = 0.03, decay = 0.08, volume = 0.25, duty = 0.3 })
  sfx.undo = moon.audio.synth({ wave = "sine", freq = 700, slide = -900, sustain = 0.01, decay = 0.08, volume = 0.2 })
  sfx.win = moon.audio.synth({ wave = "square", freq = 523, arp = 1.5, arp_time = 0.1, sustain = 0.2, decay = 0.3, volume = 0.3 })
  progress = moon.save.settings_read({ solved = {} })
  local first = 1
  for i = 1, #levels do
    if not progress.solved[tostring(i)] then first = i break end
  end
  moon.scene.switch(Level, nil, first)
end

function moon.hash()
  if not L.player then return 0 end
  local parts = { L.player.x, L.player.y, L.moves }
  for _, c in ipairs(L.crates) do parts[#parts + 1] = c.x * 100 + c.y end
  return moon.rng.hash(table.unpack(parts))
end
