-- moon.util — math and table helpers that every game ends up writing.

local M = {}
local floor, sqrt, atan, abs, min, max, exp = math.floor, math.sqrt, math.atan, math.abs, math.min, math.max, math.exp

-- ------------------------------------------------------------------ numbers
function M.clamp(v, lo, hi) return v < lo and lo or (v > hi and hi or v) end
function M.lerp(a, b, t) return a + (b - a) * t end
function M.inv_lerp(a, b, v) return a == b and 0 or (v - a) / (b - a) end
function M.remap(v, a1, b1, a2, b2) return a2 + (b2 - a2) * M.inv_lerp(a1, b1, v) end
function M.sign(v) return v > 0 and 1 or (v < 0 and -1 or 0) end
function M.round(v, step)
  step = step or 1
  return floor(v / step + 0.5) * step
end
---Move `v` toward `target` by at most `step`.
function M.approach(v, target, step)
  if v < target then return min(v + step, target) end
  return max(v - step, target)
end
---Frame-rate independent exponential smoothing: damp(current, target, 10, dt).
function M.damp(a, b, speed, dt) return b + (a - b) * exp(-speed * dt) end
function M.wrap(v, lo, hi)
  local r = hi - lo
  return lo + ((v - lo) % r + r) % r
end
---Shortest signed difference between two angles (radians).
function M.angle_diff(a, b)
  local d = (b - a) % (2 * math.pi)
  if d > math.pi then d = d - 2 * math.pi end
  return d
end
function M.lerp_angle(a, b, t) return a + M.angle_diff(a, b) * t end

-- ------------------------------------------------------------------ geometry
function M.dist(x1, y1, x2, y2)
  local dx, dy = x2 - x1, y2 - y1
  return sqrt(dx * dx + dy * dy)
end
function M.dist2(x1, y1, x2, y2)
  local dx, dy = x2 - x1, y2 - y1
  return dx * dx + dy * dy
end
function M.angle(x1, y1, x2, y2) return atan(y2 - y1, x2 - x1) end
function M.len(x, y) return sqrt(x * x + y * y) end
function M.normalize(x, y)
  local l = sqrt(x * x + y * y)
  if l == 0 then return 0, 0 end
  return x / l, y / l
end
function M.rotate(x, y, a)
  local c, s = math.cos(a), math.sin(a)
  return x * c - y * s, x * s + y * c
end
function M.from_angle(a, len)
  len = len or 1
  return math.cos(a) * len, math.sin(a) * len
end
function M.rect_overlap(ax, ay, aw, ah, bx, by, bw, bh)
  return ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah
end
function M.point_in_rect(px, py, x, y, w, h)
  return px >= x and py >= y and px < x + w and py < y + h
end
function M.circle_overlap(x1, y1, r1, x2, y2, r2)
  return M.dist2(x1, y1, x2, y2) <= (r1 + r2) * (r1 + r2)
end

-- ------------------------------------------------------------------ tables
function M.copy(t)
  local o = {}
  for k, v in pairs(t) do o[k] = v end
  return setmetatable(o, getmetatable(t))
end
function M.deep_copy(t, seen)
  if type(t) ~= "table" then return t end
  seen = seen or {}
  if seen[t] then return seen[t] end
  local o = {}
  seen[t] = o
  for k, v in pairs(t) do o[M.deep_copy(k, seen)] = M.deep_copy(v, seen) end
  return setmetatable(o, getmetatable(t))
end
function M.merge(dst, ...)
  for i = 1, select("#", ...) do
    local src = select(i, ...)
    if src then for k, v in pairs(src) do dst[k] = v end end
  end
  return dst
end
function M.keys(t)
  local o = {}
  for k in pairs(t) do o[#o + 1] = k end
  table.sort(o, function(a, b) return tostring(a) < tostring(b) end)
  return o
end
function M.map(t, f)
  local o = {}
  for i, v in ipairs(t) do o[i] = f(v, i) end
  return o
end
function M.filter(t, f)
  local o = {}
  for i, v in ipairs(t) do if f(v, i) then o[#o + 1] = v end end
  return o
end
function M.reduce(t, f, acc)
  for i, v in ipairs(t) do acc = f(acc, v, i) end
  return acc
end
function M.find(t, f)
  for i, v in ipairs(t) do if f(v, i) then return v, i end end
end
function M.index_of(t, value)
  for i, v in ipairs(t) do if v == value then return i end end
end
function M.contains(t, value) return M.index_of(t, value) ~= nil end
function M.remove_value(t, value)
  local i = M.index_of(t, value)
  if i then table.remove(t, i) end
  return i ~= nil
end
---Remove elements for which f returns true, in place (order kept). Returns the number removed.
function M.remove_if(t, f)
  local j, n = 0, #t
  for i = 1, n do
    local v = t[i]
    if not f(v, i) then
      j = j + 1
      t[j] = v
    end
  end
  for i = j + 1, n do t[i] = nil end
  return n - j
end
function M.sum(t, f)
  local s = 0
  for _, v in ipairs(t) do s = s + (f and f(v) or v) end
  return s
end
function M.count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end
function M.range(a, b, step)
  if not b then a, b = 1, a end
  step = step or 1
  local o = {}
  for i = a, b, step do o[#o + 1] = i end
  return o
end
function M.equal(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if not M.equal(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

-- ------------------------------------------------------------------ strings
function M.split(s, sep, plain)
  sep = sep or ","
  local out, i = {}, 1
  while true do
    local a, b = s:find(sep, i, plain ~= false)
    if not a then
      out[#out + 1] = s:sub(i)
      return out
    end
    out[#out + 1] = s:sub(i, a - 1)
    i = b + 1
  end
end
function M.trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
function M.starts_with(s, p) return s:sub(1, #p) == p end
function M.ends_with(s, p) return p == "" or s:sub(-#p) == p end
---Replace {name} placeholders with values from `vars`.
function M.format(s, vars)
  return (s:gsub("{([%w_%.]+)}", function(k)
    local v = vars
    for part in k:gmatch("[^%.]+") do
      if type(v) ~= "table" then return "{" .. k .. "}" end
      v = v[part]
    end
    if v == nil then return "{" .. k .. "}" end
    return tostring(v)
  end))
end

return M
