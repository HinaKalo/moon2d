-- moon.camera — 2D camera: follow with dead zone and look-ahead, bounds, zoom, rotation, shake.
--
--   local cam = moon.camera.new({ x = 0, y = 0, zoom = 1 })
--   cam:follow(player.x, player.y)          -- every tick
--   cam:update(dt)
--   cam:attach(); draw_world(); cam:detach()
--   local wx, wy = cam:to_world(moon.input.mouse())
--   map:draw(nil, cam:visible())            -- cull with the visible rectangle

local Camera = {}
Camera.__index = Camera

local function new(opts)
  opts = opts or {}
  local w, h = moon.gfx.dimensions()
  local self = setmetatable({
    x = opts.x or w / 2, y = opts.y or h / 2,       -- world point at the center of the view
    zoom = opts.zoom or 1, rotation = opts.rotation or 0,
    w = opts.w or w, h = opts.h or h,              -- view size in virtual pixels
    sx = opts.sx or 0, sy = opts.sy or 0,           -- view position on screen
    target_x = nil, target_y = nil,
    smooth = opts.smooth or 10,                     -- follow speed (higher = snappier, 0 = instant)
    deadzone_w = opts.deadzone_w or 0, deadzone_h = opts.deadzone_h or 0,
    lookahead = opts.lookahead or 0,
    bounds = opts.bounds,                           -- {x, y, w, h} in world units
    pixel_snap = opts.pixel_snap ~= false,
    shake_amount = 0, shake_time = 0, shake_duration = 0, shake_x = 0, shake_y = 0,
    trauma_decay = opts.trauma_decay or 1.5,
    trauma = 0, max_shake = opts.max_shake or 8,
    prev_x = nil, prev_y = nil,
  }, Camera)
  self.prev_x, self.prev_y = self.x, self.y
  self.rng = moon.rng.new((moon.seed or 0) + 7)
  return self
end

---Set the point to follow (call every tick). vx, vy (optional) add look-ahead in the move direction.
function Camera:follow(x, y, vx, vy)
  if self.lookahead ~= 0 and vx then
    x = x + (vx or 0) * self.lookahead
    y = y + (vy or 0) * self.lookahead
  end
  self.target_x, self.target_y = x, y
end

---Jump to a point immediately.
function Camera:look_at(x, y)
  self.x, self.y = x, y
  self.target_x, self.target_y = x, y
  self.prev_x, self.prev_y = x, y
  self:clamp()
end

function Camera:set_bounds(x, y, w, h)
  if x == nil then self.bounds = nil else self.bounds = { x = x, y = y, w = w, h = h } end
  self:clamp()
end

function Camera:clamp()
  local b = self.bounds
  if not b then return end
  local hw, hh = self.w / 2 / self.zoom, self.h / 2 / self.zoom
  if b.w <= hw * 2 then self.x = b.x + b.w / 2 else self.x = math.max(b.x + hw, math.min(self.x, b.x + b.w - hw)) end
  if b.h <= hh * 2 then self.y = b.y + b.h / 2 else self.y = math.max(b.y + hh, math.min(self.y, b.y + b.h - hh)) end
end

---Add screen shake: amount in pixels (or use :add_trauma for stacking shake).
function Camera:shake(amount, duration)
  self.shake_amount = math.max(self.shake_amount, amount or 4)
  self.shake_duration = duration or 0.25
  self.shake_time = self.shake_duration
end

---Trauma-based shake (0..1, stacks, decays over time; shake = trauma^2 * max_shake).
function Camera:add_trauma(t)
  self.trauma = math.min(1, self.trauma + t)
end

function Camera:update(dt)
  self.prev_x, self.prev_y = self.x, self.y
  if self.target_x then
    local tx, ty = self.target_x, self.target_y
    -- dead zone: only move when the target leaves the box around the center
    local dzw, dzh = self.deadzone_w / 2 / self.zoom, self.deadzone_h / 2 / self.zoom
    local gx, gy = self.x, self.y
    if tx < self.x - dzw then gx = tx + dzw elseif tx > self.x + dzw then gx = tx - dzw end
    if ty < self.y - dzh then gy = ty + dzh elseif ty > self.y + dzh then gy = ty - dzh end
    if self.smooth <= 0 then
      self.x, self.y = gx, gy
    else
      local k = 1 - math.exp(-self.smooth * dt)
      self.x = self.x + (gx - self.x) * k
      self.y = self.y + (gy - self.y) * k
    end
  end
  self:clamp()
  -- shake
  local amt = 0
  if self.shake_time > 0 then
    self.shake_time = math.max(0, self.shake_time - dt)
    amt = self.shake_amount * (self.shake_time / self.shake_duration)
    if self.shake_time == 0 then self.shake_amount = 0 end
  end
  if self.trauma > 0 then
    amt = math.max(amt, self.trauma * self.trauma * self.max_shake)
    self.trauma = math.max(0, self.trauma - self.trauma_decay * dt)
  end
  if amt > 0 then
    self.shake_x = self.rng:float(-amt, amt)
    self.shake_y = self.rng:float(-amt, amt)
  else
    self.shake_x, self.shake_y = 0, 0
  end
end

---Camera position interpolated between the last two ticks (smooth motion on any refresh rate).
function Camera:position(alpha)
  alpha = alpha or moon.sys.alpha()
  return self.prev_x + (self.x - self.prev_x) * alpha, self.prev_y + (self.y - self.prev_y) * alpha
end

---Offset and zoom such that screen = world * zoom + offset (for map culling, lights, parallax).
function Camera:view(alpha)
  local cx, cy = self:position(alpha)
  local ox = self.sx + self.w / 2 - cx * self.zoom + self.shake_x
  local oy = self.sy + self.h / 2 - cy * self.zoom + self.shake_y
  if self.pixel_snap then ox, oy = math.floor(ox + 0.5), math.floor(oy + 0.5) end
  return ox, oy, self.zoom
end

---Push the camera transform; draw the world; then :detach().
function Camera:attach(alpha)
  local g = moon.gfx
  g.push()
  if self.rotation ~= 0 then
    local cx, cy = self:position(alpha)
    g.translate(self.sx + self.w / 2 + self.shake_x, self.sy + self.h / 2 + self.shake_y)
    g.rotate(-self.rotation)
    g.scale(self.zoom)
    g.translate(-cx, -cy)
  else
    local ox, oy, z = self:view(alpha)
    g.translate(ox, oy)
    g.scale(z)
  end
end

function Camera:detach()
  moon.gfx.pop()
end

---Run fn inside the camera transform.
function Camera:draw(fn, alpha)
  self:attach(alpha)
  local ok, err = pcall(fn)
  self:detach()
  if not ok then error(err, 0) end
end

function Camera:to_world(sx, sy)
  local cx, cy = self:position()
  local x = (sx - self.sx - self.w / 2) / self.zoom
  local y = (sy - self.sy - self.h / 2) / self.zoom
  if self.rotation ~= 0 then
    local c, s = math.cos(self.rotation), math.sin(self.rotation)
    x, y = x * c - y * s, x * s + y * c
  end
  return x + cx, y + cy
end

function Camera:to_screen(wx, wy)
  local cx, cy = self:position()
  local x, y = wx - cx, wy - cy
  if self.rotation ~= 0 then
    local c, s = math.cos(-self.rotation), math.sin(-self.rotation)
    x, y = x * c - y * s, x * s + y * c
  end
  return x * self.zoom + self.sx + self.w / 2, y * self.zoom + self.sy + self.h / 2
end

---Visible world rectangle {x, y, w, h} (ignores rotation), handy for culling.
function Camera:visible(margin)
  margin = margin or 0
  local cx, cy = self:position()
  local w, h = self.w / self.zoom, self.h / self.zoom
  return { x = cx - w / 2 - margin, y = cy - h / 2 - margin, w = w + margin * 2, h = h + margin * 2 }
end

return { new = new, Camera = Camera }
