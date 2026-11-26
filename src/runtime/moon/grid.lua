-- moon.grid — 2D arrays for board/tile/puzzle games, plus hex coordinate helpers.
-- Cells are 0-based (x in 0..w-1, y in 0..h-1), matching moon.path and moon.physics tiles.
--
--   local g = moon.grid.new(8, 8, 0)
--   g:set(3, 4, "rook"); print(g:get(3, 4))
--   for x, y, v in g:each() do ... end
--   local region = g:flood(0, 0, function(v) return v == 0 end)

local Grid = {}
Grid.__index = Grid

local function new(w, h, fill)
  local self = setmetatable({ w = w, h = h, cells = {} }, Grid)
  if fill ~= nil then
    for i = 1, w * h do self.cells[i] = type(fill) == "function" and fill((i - 1) % w, (i - 1) // w) or fill end
  end
  return self
end

---Build from a list of strings (one per row), mapping characters through `legend` (or keeping them).
local function from_strings(rows, legend)
  local h = #rows
  local w = 0
  for _, r in ipairs(rows) do w = math.max(w, #r) end
  local g = new(w, h)
  for y = 0, h - 1 do
    local row = rows[y + 1]
    for x = 0, w - 1 do
      local ch = row:sub(x + 1, x + 1)
      if ch == "" then ch = " " end
      local v = ch
      if legend then v = legend[ch] end
      g:set(x, y, v)
    end
  end
  return g
end

function Grid:in_bounds(x, y) return x >= 0 and y >= 0 and x < self.w and y < self.h end
function Grid:get(x, y)
  if not self:in_bounds(x, y) then return nil end
  return self.cells[y * self.w + x + 1]
end
function Grid:set(x, y, v)
  if not self:in_bounds(x, y) then return false end
  self.cells[y * self.w + x + 1] = v
  return true
end
function Grid:fill(v) for i = 1, self.w * self.h do self.cells[i] = v end end

---Iterate x, y, value (row-major).
function Grid:each()
  local i = 0
  local n = self.w * self.h
  return function()
    i = i + 1
    if i > n then return nil end
    return (i - 1) % self.w, (i - 1) // self.w, self.cells[i]
  end
end

local dirs4 = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local dirs8 = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }
Grid.dirs4, Grid.dirs8 = dirs4, dirs8

---In-bounds neighbors as a list of {x, y, v}.
function Grid:neighbors(x, y, diagonal)
  local out = {}
  for _, d in ipairs(diagonal and dirs8 or dirs4) do
    local nx, ny = x + d[1], y + d[2]
    if self:in_bounds(nx, ny) then out[#out + 1] = { x = nx, y = ny, v = self:get(nx, ny) } end
  end
  return out
end

---Connected cells from (x, y) for which pred(value, x, y) is true. Returns a list of {x, y}.
function Grid:flood(x, y, pred, diagonal)
  local out, seen, queue, head = {}, {}, { { x, y } }, 1
  if not self:in_bounds(x, y) or not pred(self:get(x, y), x, y) then return out end
  seen[y * self.w + x] = true
  while head <= #queue do
    local c = queue[head]
    head = head + 1
    out[#out + 1] = { x = c[1], y = c[2] }
    for _, d in ipairs(diagonal and dirs8 or dirs4) do
      local nx, ny = c[1] + d[1], c[2] + d[2]
      local k = ny * self.w + nx
      if self:in_bounds(nx, ny) and not seen[k] and pred(self:get(nx, ny), nx, ny) then
        seen[k] = true
        queue[#queue + 1] = { nx, ny }
      end
    end
  end
  return out
end

---Runs of `n` or more equal values in rows and columns (match-3). Returns a list of {x, y} lists.
function Grid:find_runs(n, eq)
  eq = eq or function(a, b) return a ~= nil and a == b end
  local runs = {}
  for y = 0, self.h - 1 do
    local x = 0
    while x < self.w do
      local len = 1
      while x + len < self.w and eq(self:get(x, y), self:get(x + len, y)) do len = len + 1 end
      if len >= n then
        local run = {}
        for k = 0, len - 1 do run[#run + 1] = { x = x + k, y = y } end
        runs[#runs + 1] = run
      end
      x = x + len
    end
  end
  for x = 0, self.w - 1 do
    local y = 0
    while y < self.h do
      local len = 1
      while y + len < self.h and eq(self:get(x, y), self:get(x, y + len)) do len = len + 1 end
      if len >= n then
        local run = {}
        for k = 0, len - 1 do run[#run + 1] = { x = x, y = y + k } end
        runs[#runs + 1] = run
      end
      y = y + len
    end
  end
  return runs
end

function Grid:clone()
  local g = new(self.w, self.h)
  for i = 1, self.w * self.h do g.cells[i] = self.cells[i] end
  return g
end

---Flat 1-based array (for moon.path grid:load or physics world:set_tiles).
function Grid:to_array(map)
  local out = {}
  for i = 1, self.w * self.h do
    local v = self.cells[i]
    out[i] = map and map(v) or v
  end
  return out
end

function Grid:to_strings(fmt)
  local rows = {}
  for y = 0, self.h - 1 do
    local r = {}
    for x = 0, self.w - 1 do r[#r + 1] = fmt and fmt(self:get(x, y)) or tostring(self:get(x, y) or ".") end
    rows[#rows + 1] = table.concat(r)
  end
  return rows
end

-- ------------------------------------------------------------------ world <-> cell
function Grid.to_cell(px, py, size, ox, oy)
  return math.floor((px - (ox or 0)) / size), math.floor((py - (oy or 0)) / size)
end
function Grid.to_world(cx, cy, size, ox, oy)
  return cx * size + (ox or 0), cy * size + (oy or 0)
end

-- ------------------------------------------------------------------ hex (odd-r, pointy top)
local hex = {}
local sqrt3 = math.sqrt(3)

---Center of hex cell (col, row) for hexes of radius `size` (pointy top, odd rows shifted right).
function hex.to_pixel(col, row, size)
  local x = size * sqrt3 * (col + 0.5 * (row & 1))
  local y = size * 1.5 * row
  return x, y
end

function hex.from_pixel(x, y, size)
  local q = (sqrt3 / 3 * x - 1 / 3 * y) / size
  local r = (2 / 3 * y) / size
  -- cube round
  local cx, cz = q, r
  local cy = -cx - cz
  local rx, ry, rz = math.floor(cx + 0.5), math.floor(cy + 0.5), math.floor(cz + 0.5)
  local dx, dy, dz = math.abs(rx - cx), math.abs(ry - cy), math.abs(rz - cz)
  if dx > dy and dx > dz then rx = -ry - rz elseif dy > dz then ry = -rx - rz else rz = -rx - ry end
  local col = rx + (rz - (rz & 1)) // 2
  return col, rz
end

---Corner points of a hex (for gfx.polygon).
function hex.corners(cx, cy, size)
  local pts = {}
  for i = 0, 5 do
    local a = math.rad(60 * i - 30)
    pts[#pts + 1] = cx + size * math.cos(a)
    pts[#pts + 1] = cy + size * math.sin(a)
  end
  return pts
end

function hex.distance(c1, r1, c2, r2)
  local function cube(c, r)
    local q = c - (r - (r & 1)) // 2
    return q, r, -q - r
  end
  local ax, ay, az = cube(c1, r1)
  local bx, by, bz = cube(c2, r2)
  return math.max(math.abs(ax - bx), math.abs(ay - by), math.abs(az - bz))
end

return { new = new, from_strings = from_strings, Grid = Grid, hex = hex }
