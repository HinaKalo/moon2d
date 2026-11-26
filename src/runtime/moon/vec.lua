-- moon.vec — a small 2D vector type with operators. Use plain numbers in hot loops; use vec where
-- clarity matters more than allocation.
--
--   local vec = moon.vec
--   local v = vec(3, 4) + vec(1, 0) * 2
--   print(v:len(), v:norm(), v:angle())

local Vec = {}
Vec.__index = Vec

local function new(x, y) return setmetatable({ x = x or 0, y = y or 0 }, Vec) end

Vec.__add = function(a, b) return new(a.x + b.x, a.y + b.y) end
Vec.__sub = function(a, b) return new(a.x - b.x, a.y - b.y) end
Vec.__mul = function(a, b)
  if type(a) == "number" then return new(a * b.x, a * b.y) end
  if type(b) == "number" then return new(a.x * b, a.y * b) end
  return new(a.x * b.x, a.y * b.y)
end
Vec.__div = function(a, b)
  if type(b) == "number" then return new(a.x / b, a.y / b) end
  return new(a.x / b.x, a.y / b.y)
end
Vec.__unm = function(a) return new(-a.x, -a.y) end
Vec.__eq = function(a, b) return a.x == b.x and a.y == b.y end
Vec.__tostring = function(a) return ("vec(%g, %g)"):format(a.x, a.y) end

function Vec:len() return math.sqrt(self.x * self.x + self.y * self.y) end
function Vec:len2() return self.x * self.x + self.y * self.y end
function Vec:norm()
  local l = self:len()
  if l == 0 then return new(0, 0) end
  return new(self.x / l, self.y / l)
end
function Vec:dot(o) return self.x * o.x + self.y * o.y end
function Vec:cross(o) return self.x * o.y - self.y * o.x end
function Vec:angle() return math.atan(self.y, self.x) end
function Vec:rotate(a)
  local c, s = math.cos(a), math.sin(a)
  return new(self.x * c - self.y * s, self.x * s + self.y * c)
end
function Vec:perp() return new(-self.y, self.x) end
function Vec:dist(o) return (o - self):len() end
function Vec:lerp(o, t) return new(self.x + (o.x - self.x) * t, self.y + (o.y - self.y) * t) end
function Vec:clone() return new(self.x, self.y) end
function Vec:unpack() return self.x, self.y end
function Vec:limit(max_len)
  local l = self:len()
  if l > max_len and l > 0 then return self * (max_len / l) end
  return self:clone()
end

local M = setmetatable({ new = new, Vec = Vec }, { __call = function(_, x, y) return new(x, y) end })
function M.from_angle(a, len) return new(math.cos(a) * (len or 1), math.sin(a) * (len or 1)) end
function M.is(v) return getmetatable(v) == Vec end
return M
