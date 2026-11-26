-- Hex Skirmish — turn-based tactics showing: hex grids (moon.grid.hex + moon.path with
-- topology "hex_odd_r"), movement ranges (grid:reachable), A* paths animated step by step with
-- moon.timer scripts, line of sight for ranged attacks, a simple enemy AI, and moon.ui buttons.
local g, input, util = moon.gfx, moon.input, moon.util
local hex = moon.grid.hex

local SIZE = 14             -- hex radius in pixels
local OX, OY = 30, 34       -- map offset
local TERRAIN = {
  "..^^......",
  "..^...ff..",
  "....~~ff..",
  ".ff.~~....",
  ".ff....^^.",
  "....ff.^..",
  "..~~ff....",
  "..~.......",
}
-- . plains (cost 1)  f forest (cost 2, +1 defense)  ^ mountain (blocked)  ~ water (blocked)

local COLORS = { ["."] = 0x6aa65bff, f = 0x2f6b4fff, ["^"] = 0x8b8d99ff, ["~"] = 0x3b6fc9ff }
local CLASSES = {
  knight = { hp = 12, move = 4, atk = 5, range = 1, color = 0x41a6f6ff, letter = "K" },
  archer = { hp = 8, move = 3, atk = 4, range = 3, color = 0xa7f070ff, letter = "A" },
  brute = { hp = 14, move = 3, atk = 4, range = 1, color = 0xb13e53ff, letter = "B" },
  slinger = { hp = 7, move = 4, atk = 3, range = 2, color = 0xef7d57ff, letter = "S" },
}

local S = {}

local function cell_center(c, r)
  local x, y = hex.to_pixel(c, r, SIZE)
  return x + OX, y + OY
end

local function unit_at(c, r)
  for _, u in ipairs(S.units) do
    if u.hp > 0 and u.c == c and u.r == r then return u end
  end
end

-- the pathfinding grid: terrain costs, other units block movement
local function nav_grid(for_unit)
  local grid = S.path
  for r = 0, S.rows - 1 do
    for c = 0, S.cols - 1 do
      local ch = TERRAIN[r + 1]:sub(c + 1, c + 1)
      local cost = (ch == "." and 1) or (ch == "f" and 2) or 0
      grid:set(c, r, cost)
    end
  end
  for _, u in ipairs(S.units) do
    if u.hp > 0 and u ~= for_unit then grid:set(u.c, u.r, 0) end
  end
  return grid
end

local function new_unit(class, team, c, r)
  local k = CLASSES[class]
  return { class = class, team = team, c = c, r = r, hp = k.hp, max = k.hp, move = k.move, atk = k.atk, range = k.range,
    color = k.color, letter = k.letter, moved = false, acted = false, dx = 0, dy = 0 }
end

function moon.load()
  input.bind("left", { "left", "a", "pad:dpleft" })
  input.bind("right", { "right", "d", "pad:dpright" })
  input.bind("up", { "up", "w", "pad:dpup" })
  input.bind("down", { "down", "s", "pad:dpdown" })
  input.bind("confirm", { "z", "space", "pad:a" })
  input.bind("cancel", { "x", "pad:b" })
  input.bind("click", { "mouse:left" })
  input.bind("end", { "e", "pad:start" })
  S.rng = moon.rng.new(moon.seed)
  S.cols, S.rows = #TERRAIN[1], #TERRAIN
  S.path = moon.path.grid(S.cols, S.rows, { topology = "hex_odd_r" })
  S.units = {
    new_unit("knight", "blue", 1, 2), new_unit("archer", "blue", 0, 4), new_unit("knight", "blue", 1, 5),
    new_unit("brute", "red", 8, 1), new_unit("slinger", "red", 9, 3), new_unit("brute", "red", 8, 6),
  }
  for _, u in ipairs(S.units) do u.dx, u.dy = cell_center(u.c, u.r) end
  S.turn, S.round = "blue", 1
  S.cursor = { c = 1, r = 2 }
  S.busy = false
  S.log = {}
  S.sfx = {
    move = moon.audio.synth({ wave = "triangle", freq = 300, sustain = 0.01, decay = 0.05, volume = 0.2 }),
    hit = moon.audio.synth({ wave = "noise", freq = 300, slide = -400, sustain = 0.02, decay = 0.15, volume = 0.4 }),
    select = moon.audio.synth({ wave = "square", freq = 880, sustain = 0.01, decay = 0.04, volume = 0.15 }),
  }
  S.fx = moon.fx.particles({ max = 300, life = { 0.3, 0.6 }, speed = { 20, 60 }, spread = math.pi * 2, size = { 3, 0 }, colors = { 0xffffffff, 0xb13e5300 } })
end

local function say(text)
  table.insert(S.log, 1, text)
  if #S.log > 4 then table.remove(S.log) end
end

-- ---------------------------------------------------------------------------- actions
local function in_range(a, b)
  local d = hex.distance(a.c, a.r, b.c, b.r)
  if d > a.range then return false end
  if a.range > 1 then
    -- ranged attacks need line of sight through mountains
    local grid = nav_grid(a)
    for _, u in ipairs(S.units) do if u.hp > 0 then grid:set(u.c, u.r, 1) end end
    return grid:line_of_sight(a.c, a.r, b.c, b.r)
  end
  return true
end

local function attack(a, b, wait)
  local forest = TERRAIN[b.r + 1]:sub(b.c + 1, b.c + 1) == "f"
  local dmg = math.max(1, a.atk - (forest and 1 or 0) + S.rng:int(-1, 1))
  -- lunge animation
  local ax, ay = a.dx, a.dy
  local bx, by = cell_center(b.c, b.r)
  moon.tween.to(a, 0.1, { dx = ax + (bx - ax) * 0.3, dy = ay + (by - ay) * 0.3 }, { on_done = function() moon.tween.to(a, 0.15, { dx = ax, dy = ay }) end })
  if wait then wait(0.1) end
  b.hp = b.hp - dmg
  b.flash = 0.2
  S.fx:emit(14, bx, by)
  S.sfx.hit:play()
  say(("%s %s hits %s %s for %d%s"):format(a.team, a.class, b.team, b.class, dmg, b.hp <= 0 and " - defeated!" or ""))
  a.acted = true
  a.moved = true
end

---Walk a unit along a path, one hex at a time (runs inside a timer script).
local function walk(u, path, wait)
  for _, step in ipairs(path) do
    u.c, u.r = step.x, step.y
    local x, y = cell_center(u.c, u.r)
    moon.tween.to(u, 0.12, { dx = x, dy = y }, { ease = "in_out_quad" })
    S.sfx.move:play({ pitch = 0.9 + #path * 0.02 })
    wait(0.13)
  end
  u.moved = true
end

local function alive(team)
  local n = 0
  for _, u in ipairs(S.units) do if u.team == team and u.hp > 0 then n = n + 1 end end
  return n
end

local function check_end()
  if alive("red") == 0 then S.winner = "blue" end
  if alive("blue") == 0 then S.winner = "red" end
  return S.winner ~= nil
end

local function enemy_turn()
  S.busy = true
  moon.timer.script(function(wait)
    for _, e in ipairs(S.units) do
      if e.team == "red" and e.hp > 0 and not check_end() then
        -- nearest blue unit by path distance
        local target, best_path, best_cost
        for _, b in ipairs(S.units) do
          if b.team == "blue" and b.hp > 0 then
            if in_range(e, b) then
              target, best_path, best_cost = b, {}, 0
              break
            end
            local grid = nav_grid(e)
            grid:set(b.c, b.r, 1)
            local path, cost = grid:find(e.c, e.r, b.c, b.r)
            if path and (not best_cost or cost < best_cost) then
              target, best_path, best_cost = b, path, cost
            end
          end
        end
        if target then
          -- move along the path while budget allows, stop when in range
          local steps, spent = {}, 0
          local grid = nav_grid(e)
          for _, p in ipairs(best_path) do
            if in_range({ c = steps[#steps] and steps[#steps].x or e.c, r = steps[#steps] and steps[#steps].y or e.r, range = e.range }, target) then break end
            local cost = grid:get(p.x, p.y)
            if cost == 0 or spent + cost > e.move or unit_at(p.x, p.y) then break end
            spent = spent + cost
            steps[#steps + 1] = p
          end
          if #steps > 0 then walk(e, steps, wait) end
          wait(0.15)
          if in_range(e, target) then attack(e, target, wait) end
          wait(0.35)
        end
      end
    end
    check_end()
    S.turn = "blue"
    S.round = S.round + 1
    for _, u in ipairs(S.units) do u.moved, u.acted = false, false end
    S.busy = false
  end)
end

local function end_turn()
  S.selected = nil
  S.turn = "red"
  enemy_turn()
end

local function select_cell(c, r)
  if S.busy or S.winner or S.turn ~= "blue" then return end
  local u = unit_at(c, r)
  local sel = S.selected
  if u and u.team == "blue" and not u.acted then
    S.selected = u
    S.sfx.select:play()
    S.range = (not u.moved) and nav_grid(u):reachable(u.c, u.r, u.move) or {}
    return
  end
  if not sel then return end
  if u and u.team == "red" then
    if in_range(sel, u) then
      S.busy = true
      moon.timer.script(function(wait)
        attack(sel, u, wait)
        wait(0.3)
        S.selected, S.busy = nil, false
        check_end()
      end)
    else
      say("out of range")
    end
    return
  end
  if not sel.moved then
    for _, cell in ipairs(S.range or {}) do
      if cell.x == c and cell.y == r then
        local path = nav_grid(sel):find(sel.c, sel.r, c, r)
        if path then
          S.busy = true
          moon.timer.script(function(wait)
            walk(sel, path, wait)
            S.range = {}
            S.busy = false
          end)
        end
        return
      end
    end
  end
end

-- ---------------------------------------------------------------------------- update
function moon.update(dt)
  S.fx:update(dt)
  for _, u in ipairs(S.units) do u.flash = math.max(0, (u.flash or 0) - dt) end
  if S.winner then return end
  -- keyboard cursor
  local cur = S.cursor
  if input.pressed("left") then cur.c = math.max(0, cur.c - 1) end
  if input.pressed("right") then cur.c = math.min(S.cols - 1, cur.c + 1) end
  if input.pressed("up") then cur.r = math.max(0, cur.r - 1) end
  if input.pressed("down") then cur.r = math.min(S.rows - 1, cur.r + 1) end
  -- mouse hover
  local mx, my = input.mouse()
  local mc, mr = hex.from_pixel(mx - OX, my - OY, SIZE)
  if mc >= 0 and mr >= 0 and mc < S.cols and mr < S.rows and (S.last_mx ~= mx or S.last_my ~= my) then
    cur.c, cur.r = mc, mr
  end
  S.last_mx, S.last_my = mx, my
  if input.pressed("confirm") or (input.pressed("click") and mc >= 0 and mc < S.cols and mr >= 0 and mr < S.rows) then
    select_cell(cur.c, cur.r)
  end
  if input.pressed("cancel") then S.selected, S.range = nil, nil end
  if input.pressed("end") and S.turn == "blue" and not S.busy then end_turn() end
end

-- ---------------------------------------------------------------------------- draw
local function draw_hex(c, r, fill, line)
  local x, y = cell_center(c, r)
  local pts = hex.corners(x, y, SIZE - 0.5)
  if fill then
    g.set_color(fill)
    g.polygon("fill", pts)
  end
  if line then
    g.set_color(line)
    g.polygon("line", pts)
  end
end

function moon.draw()
  local W, H = g.dimensions()
  g.clear(0x1a1c2cff)
  for r = 0, S.rows - 1 do
    for c = 0, S.cols - 1 do
      local ch = TERRAIN[r + 1]:sub(c + 1, c + 1)
      draw_hex(c, r, COLORS[ch], 0x1a1c2c60)
      local x, y = cell_center(c, r)
      if ch == "f" then
        g.set_color(0x1e4a37ff)
        g.triangle("fill", x - 4, y + 3, x + 4, y + 3, x, y - 6)
      elseif ch == "^" then
        g.set_color(0xc0cbdcff)
        g.triangle("fill", x - 6, y + 4, x + 6, y + 4, x, y - 7)
      end
    end
  end
  -- movement range
  if S.selected and S.range then
    for _, cell in ipairs(S.range) do draw_hex(cell.x, cell.y, 0x73eff750, nil) end
    for _, u in ipairs(S.units) do
      if u.team == "red" and u.hp > 0 and in_range(S.selected, u) then draw_hex(u.c, u.r, 0xb13e5370, 0xff6b97ff) end
    end
  end
  -- planned path preview
  if S.selected and not S.selected.moved and not S.busy then
    local path = nav_grid(S.selected):find(S.selected.c, S.selected.r, S.cursor.c, S.cursor.r, S.selected.move)
    if path then
      g.set_color(0xffffffc0)
      g.line_width(2)
      local px, py = S.selected.dx, S.selected.dy
      for _, p in ipairs(path) do
        local x, y = cell_center(p.x, p.y)
        g.line(px, py, x, y)
        px, py = x, y
      end
      g.line_width(1)
    end
  end
  draw_hex(S.cursor.c, S.cursor.r, nil, 0xffcd75ff)
  -- units
  for _, u in ipairs(S.units) do
    if u.hp > 0 then
      local x, y = u.dx, u.dy
      g.set_color(0x1a1c2c80)
      g.ellipse("fill", x, y + 7, 7, 3)
      g.set_color((u.flash or 0) > 0 and 0xffffffff or u.color)
      if u.acted and u.team == S.turn then g.set_color(0x566c86ff) end
      g.circle("fill", x, y, 7)
      g.set_color(u == S.selected and 0xffcd75ff or 0x1a1c2cff)
      g.circle("line", x, y, 7)
      g.print(u.letter, x - 3, y - 4, { size = 10, color = 0x1a1c2cff })
      -- hp bar
      g.set_color(0x1a1c2cff)
      g.rect("fill", x - 8, y - 12, 16, 3)
      g.set_color(u.team == "blue" and 0x38b764ff or 0xef7d57ff)
      g.rect("fill", x - 8, y - 12, 16 * u.hp / u.max, 3)
    end
  end
  S.fx:draw()

  -- side panel (moon.ui)
  local ui = moon.ui
  ui.begin()
  ui.panel(W - 112, 4, 108, nil, { title = ("Round %d - %s"):format(S.round, S.turn == "blue" and "your turn" or "enemy turn") })
  local sel = S.selected
  if sel then
    ui.label(("%s  hp %d/%d\nmove %d  atk %d  rng %d"):format(sel.class, sel.hp, sel.max, sel.move, sel.atk, sel.range))
  else
    ui.label("select a blue unit")
  end
  if S.turn == "blue" and not S.busy and not S.winner then
    if ui.button("End turn") then end_turn() end
  else
    ui.button("End turn", { disabled = true })
  end
  ui.end_panel()
  ui.finish()
  for i, line in ipairs(S.log) do
    g.print(line, 4, H - 12 * i - 2, { size = 10, color = i == 1 and 0xf4f4f4ff or 0x94b0c2ff })
  end
  g.print("click/Z select & act   X cancel   E end turn", 4, 4, { size = 10, color = 0x94b0c2ff })
  if S.winner then
    g.set_color(0x1a1c2cc0)
    g.rect("fill", 0, H / 2 - 20, W, 40)
    g.print(S.winner == "blue" and "VICTORY" or "DEFEAT", 0, H / 2 - 10, { size = 20, align = "center", width = W, color = S.winner == "blue" and 0xa7f070ff or 0xff6b97ff })
  end
  g.set_color("white")
end

function moon.hash()
  local parts = {}
  for _, u in ipairs(S.units) do
    parts[#parts + 1] = u.c
    parts[#parts + 1] = u.r
    parts[#parts + 1] = u.hp
  end
  return moon.rng.hash(table.unpack(parts))
end
