-- moon.kit.td — tower defense: creeps along paths, towers with targeting modes, splash and slow.
--
--   local td = moon.kit.td.new({ paths = { { { 0, 50 }, { 200, 50 }, { 200, 150 }, { 320, 150 } } }, lives = 20 })
--   moon.kit.td.spawn(td, { hp = 20, speed = 30, reward = 5, path = 1 })
--   moon.kit.td.build(td, { x = 120, y = 80, range = 60, rate = 1.2, damage = 5, target = "first",
--                           splash = 16, slow = { factor = 0.5, time = 1 } })
--   for _, ev in ipairs(moon.kit.td.update(td, dt)) do ... end   -- { "kill", creep, reward } { "leak", creep } { "shot", tower, creep }
--   moon.kit.td.upgrade(td, tower_index, { damage = 3, range = 10 })
--   moon.kit.td.draw_debug(td)
--
-- Targeting: "first" (furthest along), "last", "strong" (most hp), "close". Everything is plain
-- data (save td directly). Use moon.kit.waves-like data with spawn() for waves of creeps.

local M = {}

local function seg_len(a, b)
  local dx, dy = b[1] - a[1], b[2] - a[2]
  return math.sqrt(dx * dx + dy * dy)
end

function M.new(opts)
  local td = { paths = opts.paths or {}, creeps = {}, towers = {}, lives = opts.lives or 20, next_id = 1, lengths = {} }
  for pi, p in ipairs(td.paths) do
    local total = 0
    for i = 1, #p - 1 do total = total + seg_len(p[i], p[i + 1]) end
    td.lengths[pi] = total
  end
  return td
end

---Position along a path at distance d.
function M.point(td, path, d)
  local p = td.paths[path]
  for i = 1, #p - 1 do
    local l = seg_len(p[i], p[i + 1])
    if d <= l then
      local t = l > 0 and d / l or 0
      return p[i][1] + (p[i + 1][1] - p[i][1]) * t, p[i][2] + (p[i + 1][2] - p[i][2]) * t
    end
    d = d - l
  end
  return p[#p][1], p[#p][2]
end

function M.spawn(td, c)
  local creep = { id = td.next_id, hp = c.hp or 10, max_hp = c.hp or 10, speed = c.speed or 30, reward = c.reward or 1,
    path = c.path or 1, d = 0, slow = 0, slow_factor = 1, kind = c.kind }
  td.next_id = td.next_id + 1
  creep.x, creep.y = M.point(td, creep.path, 0)
  td.creeps[#td.creeps + 1] = creep
  return creep
end

function M.build(td, t)
  local tower = { x = t.x, y = t.y, range = t.range or 60, rate = t.rate or 1, damage = t.damage or 5,
    target = t.target or "first", splash = t.splash, slow = t.slow, cd = 0, kind = t.kind, level = 1 }
  td.towers[#td.towers + 1] = tower
  return tower
end

function M.upgrade(td, index, add)
  local t = td.towers[index]
  for k, v in pairs(add or {}) do t[k] = (t[k] or 0) + v end
  t.level = t.level + 1
  return t
end

local function pick(td, tower)
  local best, bv
  local r2 = tower.range * tower.range
  for _, c in ipairs(td.creeps) do
    local dx, dy = c.x - tower.x, c.y - tower.y
    local d2 = dx * dx + dy * dy
    if d2 <= r2 then
      local v
      if tower.target == "last" then v = -c.d
      elseif tower.target == "strong" then v = c.hp
      elseif tower.target == "close" then v = -d2
      else v = c.d end
      if not bv or v > bv or (v == bv and c.id < best.id) then best, bv = c, v end
    end
  end
  return best
end

local function damage(td, c, amount, events, tower)
  c.hp = c.hp - amount
  if tower.slow then
    c.slow = math.max(c.slow, tower.slow.time or 1)
    c.slow_factor = math.min(c.slow_factor, tower.slow.factor or 0.5)
  end
end

---Advance creeps and towers. Returns events: { "shot", tower, creep }, { "kill", creep, reward },
---{ "leak", creep } (lives go down).
function M.update(td, dt)
  local events = {}
  -- move
  for _, c in ipairs(td.creeps) do
    if c.slow > 0 then
      c.slow = c.slow - dt
      if c.slow <= 0 then c.slow_factor = 1 end
    end
    c.d = c.d + c.speed * c.slow_factor * dt
    c.x, c.y = M.point(td, c.path, c.d)
  end
  -- shoot
  for _, t in ipairs(td.towers) do
    t.cd = t.cd - dt
    if t.cd <= 0 then
      local c = pick(td, t)
      if c then
        t.cd = 1 / t.rate
        events[#events + 1] = { "shot", t, c }
        if t.splash then
          local s2 = t.splash * t.splash
          for _, o in ipairs(td.creeps) do
            local dx, dy = o.x - c.x, o.y - c.y
            if dx * dx + dy * dy <= s2 then damage(td, o, t.damage, events, t) end
          end
        else
          damage(td, c, t.damage, events, t)
        end
      else
        t.cd = 0
      end
    end
  end
  -- deaths and leaks
  local j = 0
  for i = 1, #td.creeps do
    local c = td.creeps[i]
    if c.hp <= 0 then
      events[#events + 1] = { "kill", c, c.reward }
    elseif c.d >= td.lengths[c.path] then
      td.lives = td.lives - 1
      events[#events + 1] = { "leak", c }
    else
      j = j + 1
      td.creeps[j] = c
    end
  end
  for i = j + 1, #td.creeps do td.creeps[i] = nil end
  return events
end

function M.draw_debug(td)
  local g = moon.gfx
  g.set_color(0x5d6d9aff)
  for _, p in ipairs(td.paths) do
    for i = 1, #p - 1 do g.line(p[i][1], p[i][2], p[i + 1][1], p[i + 1][2]) end
  end
  for _, t in ipairs(td.towers) do
    g.set_color(0x41a6f640)
    g.circle("line", t.x, t.y, t.range)
    g.set_color(0x41a6f6ff)
    g.rect("fill", t.x - 4, t.y - 4, 8, 8)
  end
  for _, c in ipairs(td.creeps) do
    g.set_color(c.slow > 0 and 0x73eff7ff or 0xb13e53ff)
    g.circle("fill", c.x, c.y, 4)
  end
  g.set_color("white")
end

return M
