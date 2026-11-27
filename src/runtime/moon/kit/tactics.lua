-- moon.kit.tactics — grid tactics: units on a moon.path grid, move ranges that respect other units,
-- attack ranges, a damage forecast, phases and a simple utility AI.
--
--   local t = moon.kit.tactics.new(grid, { sides = { "player", "enemy" } })   -- grid: moon.path.grid
--   tactics.add(t, { id = "knight", side = "player", x = 1, y = 2, move = 4, range = 1,
--                    stats = moon.kit.stats.new({ atk = 7, def = 2, max_hp = 20 }, { hp = "max_hp" }) })
--   tactics.moves(t, "knight")                -- reachable cells { x, y, cost } (units block, allies pass)
--   tactics.move(t, "knight", 3, 4)           -- if reachable; marks the unit moved
--   tactics.targets(t, "knight")              -- enemy units in attack range from where it stands
--   tactics.forecast(t, "knight", "orc")      -- { damage, kills, counter } without changing anything
--   tactics.attack(t, "knight", "orc", rng)   -- returns the hit (and the counter, if any)
--   tactics.end_turn(t)                       -- next side's phase; units refresh
--   tactics.ai_turn(t, rng)                   -- the current side plays: approach, attack the best target
--   tactics.over(t)                           -- nil or the winning side
--
-- Units are plain tables (save t.units and t.phase). Distances use the grid's topology.

local stats = require("moon.kit.stats")
local combat = require("moon.kit.combat")

local M = {}

function M.new(grid, opts)
  opts = opts or {}
  return { grid = grid, units = {}, sides = opts.sides or { "player", "enemy" }, phase = 1, turn = 1 }
end

function M.add(t, u)
  u.moved, u.acted = false, false
  u.move, u.range = u.move or 4, u.range or 1
  t.units[#t.units + 1] = u
  return u
end

local function alive(u) return not stats.empty(u.stats, "hp") end

function M.unit(t, id)
  for _, u in ipairs(t.units) do if u.id == id then return u end end
end

function M.at(t, x, y)
  for _, u in ipairs(t.units) do
    if alive(u) and u.x == x and u.y == y then return u end
  end
end

local function side_now(t) return t.sides[t.phase] end

-- block enemies of `u` on the grid while computing its moves
local function with_blockers(t, u, fn)
  local g = t.grid
  g:clear_blocks()
  for _, o in ipairs(t.units) do
    if o ~= u and alive(o) and o.side ~= u.side then g:block(o.x, o.y) end
  end
  local ok, r = pcall(fn)
  g:clear_blocks()
  if not ok then error(r, 0) end
  return r
end

---Cells the unit can end its move on (no other unit standing there).
function M.moves(t, id)
  local u = M.unit(t, id)
  if not u or u.moved or not alive(u) then return {} end
  local cells = with_blockers(t, u, function() return t.grid:reachable(u.x, u.y, u.move) end)
  local out = {}
  for _, c in ipairs(cells) do
    if not M.at(t, c.x, c.y) then out[#out + 1] = c end
  end
  return out
end

function M.move(t, id, x, y)
  local u = M.unit(t, id)
  for _, c in ipairs(M.moves(t, id)) do
    if c.x == x and c.y == y then
      u.x, u.y, u.moved = x, y, true
      return true
    end
  end
  return false
end

local function in_range(t, u, o, ux, uy)
  local d = t.grid:distance(ux or u.x, uy or u.y, o.x, o.y)
  return d >= (u.min_range or 1) and d <= u.range
end

---Enemy units the unit can attack from its cell (or from ux, uy).
function M.targets(t, id, ux, uy)
  local u = M.unit(t, id)
  local out = {}
  for _, o in ipairs(t.units) do
    if alive(o) and o.side ~= u.side and in_range(t, u, o, ux, uy) then out[#out + 1] = o end
  end
  return out
end

local function spec_of(u) return u.attack or { power = 0 } end

---Expected result of u attacking o (no randomness: crits off, no variance).
function M.forecast(t, id, target_id)
  local u, o = M.unit(t, id), M.unit(t, target_id)
  local spec = {}
  for k, v in pairs(spec_of(u)) do spec[k] = v end
  spec.crit, spec.variance = 0, 0
  local h = combat.damage(u.stats, o.stats, spec)
  local hp = stats.pool(o.stats, "hp")
  local f = { damage = h.amount, kills = h.amount >= hp }
  if not f.kills and in_range(t, o, u) then
    local cs = {}
    for k, v in pairs(spec_of(o)) do cs[k] = v end
    cs.crit, cs.variance = 0, 0
    f.counter = combat.damage(o.stats, u.stats, cs).amount
  end
  return f
end

---Attack (the target counters if it survives and is in range). Returns the hit and the counter hit.
function M.attack(t, id, target_id, rng)
  local u, o = M.unit(t, id), M.unit(t, target_id)
  if u.acted or not in_range(t, u, o) then return nil end
  local h = combat.damage(u.stats, o.stats, spec_of(u), rng)
  stats.change(o.stats, "hp", -h.amount)
  u.acted, u.moved = true, true
  local counter
  if alive(o) and in_range(t, o, u) then
    counter = combat.damage(o.stats, u.stats, spec_of(o), rng)
    stats.change(u.stats, "hp", -counter.amount)
  end
  return h, counter
end

function M.end_turn(t)
  t.phase = t.phase % #t.sides + 1
  if t.phase == 1 then t.turn = t.turn + 1 end
  for _, u in ipairs(t.units) do
    if u.side == side_now(t) then u.moved, u.acted = false, false end
  end
end

function M.over(t)
  local left = {}
  local n = 0
  for _, u in ipairs(t.units) do
    if alive(u) and not left[u.side] then
      left[u.side] = true
      n = n + 1
    end
  end
  if n <= 1 then return next(left) or "none" end
  return nil
end

---Play the current side: each unit moves to the cell that lets it hit the most valuable target
---(kills first, then damage minus counter damage), or toward the nearest enemy. Returns actions taken.
function M.ai_turn(t, rng)
  local side = side_now(t)
  local actions = {}
  for _, u in ipairs(t.units) do
    if u.side == side and alive(u) and M.over(t) == nil then
      local best, best_score, best_cell
      local cells = M.moves(t, u.id)
      table.insert(cells, 1, { x = u.x, y = u.y, cost = 0 })
      for _, c in ipairs(cells) do
        for _, o in ipairs(M.targets(t, u.id, c.x, c.y)) do
          local ox, oy = u.x, u.y
          u.x, u.y = c.x, c.y
          local f = M.forecast(t, u.id, o.id)
          u.x, u.y = ox, oy
          local score = f.damage - (f.counter or 0) * 0.7 + (f.kills and 100 or 0) - c.cost * 0.01
          if not best_score or score > best_score then best, best_score, best_cell = o, score, c end
        end
      end
      if best then
        if best_cell.x ~= u.x or best_cell.y ~= u.y then M.move(t, u.id, best_cell.x, best_cell.y) end
        local h = M.attack(t, u.id, best.id, rng)
        actions[#actions + 1] = { unit = u.id, target = best.id, hit = h }
      else
        -- approach the nearest enemy
        local near, nd
        for _, o in ipairs(t.units) do
          if alive(o) and o.side ~= u.side then
            local d = t.grid:distance(u.x, u.y, o.x, o.y)
            if not nd or d < nd then near, nd = o, d end
          end
        end
        if near then
          local pick, pd
          for _, c in ipairs(M.moves(t, u.id)) do
            local d = t.grid:distance(c.x, c.y, near.x, near.y)
            if not pd or d < pd then pick, pd = c, d end
          end
          if pick and pd < nd then
            M.move(t, u.id, pick.x, pick.y)
            actions[#actions + 1] = { unit = u.id, move = { pick.x, pick.y } }
          end
        end
      end
    end
  end
  return actions
end

return M
