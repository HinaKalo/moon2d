-- moon.platformer — a tight platformer character controller on top of moon.physics.
-- Feel features: coyote time, jump buffering, variable jump height, apex hang, corner correction,
-- one-way platforms with drop-through, wall slide/jump (optional). All timings are in seconds.
--
--   local world = moon.physics.world()
--   local p = moon.platformer.new(world, 32, 32, 10, 14, { data = player })
--   function moon.update(dt)
--     p:update(dt, {
--       x = moon.input.axis("left", "right"),
--       jump = moon.input.pressed("jump", 0),     -- this tick's press (buffering is built in)
--       jump_held = moon.input.down("jump"),
--       down = moon.input.down("down"),
--     })
--   end
--   -- p.x, p.y, p.vx, p.vy, p.on_ground, p.facing, p.state ("idle"|"run"|"jump"|"fall"|"wall")

local M = {}
local P = {}
P.__index = P

M.defaults = {
  gravity = 900, max_fall = 360,
  run_speed = 110, accel = 1400, decel = 1600, air_accel = 900, air_decel = 500,
  jump_speed = 270, jump_cut = 0.45,         -- velocity multiplier when jump is released early
  apex_threshold = 30, apex_gravity = 0.5,   -- softer gravity near the apex while holding jump
  coyote = 0.09, buffer = 0.12,
  corner_correction = 4,                     -- pixels nudged around ceiling corners
  wall_slide = false, wall_slide_speed = 60, wall_jump_x = 160, wall_jump_y = 250, wall_lock = 0.12,
  drop_through = true,
  max_air_jumps = 0,
}

function M.new(world, x, y, w, h, opts)
  opts = opts or {}
  local self = setmetatable({
    world = world, w = w, h = h, x = x, y = y, vx = 0, vy = 0,
    prev_x = x, prev_y = y,
    on_ground = false, was_ground = false, facing = 1, state = "idle",
    coyote_t = 0, buffer_t = 0, jumping = false, wall = 0, wall_lock_t = 0,
    air_jumps = 0, drop_t = 0, hits = nil, landed = false, jumped = false,
    cfg = {},
  }, P)
  for k, v in pairs(M.defaults) do self.cfg[k] = v end
  for k, v in pairs(opts) do if M.defaults[k] ~= nil then self.cfg[k] = v end end
  self.body = world:add(x, y, w, h, { kind = "actor", layer = opts.layer or 2, mask = opts.mask or 1, data = opts.data })
  return self
end

local function approach(v, t, d)
  if v < t then return math.min(v + d, t) end
  return math.max(v - d, t)
end

function P:_touching_wall(dir)
  return not self.world:free(self.x + dir, self.y + 1, self.w, self.h - 2, self.cfg.mask, self.body)
end

---Advance one tick. input = {x = -1..1, jump = bool (pressed this tick), jump_held = bool, down = bool}
function P:update(dt, input)
  local c = self.cfg
  self.prev_x, self.prev_y = self.x, self.y
  self.landed, self.jumped = false, false
  local ix = input.x or 0
  if ix ~= 0 then self.facing = ix > 0 and 1 or -1 end

  -- timers
  if self.on_ground then
    self.coyote_t = c.coyote
    self.air_jumps = 0
  else
    self.coyote_t = math.max(0, self.coyote_t - dt)
  end
  if input.jump then self.buffer_t = c.buffer else self.buffer_t = math.max(0, self.buffer_t - dt) end
  self.wall_lock_t = math.max(0, self.wall_lock_t - dt)
  self.drop_t = math.max(0, self.drop_t - dt)

  -- drop through one-way platforms
  if c.drop_through and input.down and input.jump and self.on_ground then
    self.drop_t = 0.15
    self.buffer_t, self.coyote_t = 0, 0
    self.vy = 40
  end

  -- horizontal
  if self.wall_lock_t <= 0 then
    local target = ix * c.run_speed
    local a
    if self.on_ground then a = (ix ~= 0) and c.accel or c.decel else a = (ix ~= 0) and c.air_accel or c.air_decel end
    self.vx = approach(self.vx, target, a * dt)
  end

  -- wall contact
  self.wall = 0
  if c.wall_slide and not self.on_ground then
    if self:_touching_wall(1) and ix > 0 then self.wall = 1 elseif self:_touching_wall(-1) and ix < 0 then self.wall = -1 end
  end

  -- jumping
  if self.buffer_t > 0 then
    if self.coyote_t > 0 then
      self.vy = -c.jump_speed
      self.jumping, self.jumped = true, true
      self.buffer_t, self.coyote_t = 0, 0
    elseif self.wall ~= 0 then
      self.vy = -c.wall_jump_y
      self.vx = -self.wall * c.wall_jump_x
      self.facing = -self.wall
      self.wall_lock_t = c.wall_lock
      self.jumping, self.jumped = true, true
      self.buffer_t = 0
    elseif self.air_jumps < c.max_air_jumps then
      self.air_jumps = self.air_jumps + 1
      self.vy = -c.jump_speed
      self.jumping, self.jumped = true, true
      self.buffer_t = 0
    end
  end
  if self.jumping and not input.jump_held and self.vy < 0 then
    self.vy = self.vy * c.jump_cut
    self.jumping = false
  end
  if self.vy >= 0 then self.jumping = false end

  -- gravity (softer at the apex while jump is held)
  local g = c.gravity
  if input.jump_held and math.abs(self.vy) < c.apex_threshold then g = g * c.apex_gravity end
  self.vy = math.min(self.vy + g * dt, c.max_fall)
  if self.wall ~= 0 and self.vy > c.wall_slide_speed then self.vy = c.wall_slide_speed end

  -- move: x then y
  local nx, ny, hits = self.world:move(self.body, self.vx * dt, 0)
  self.x, self.y = nx, ny
  local hit_wall = false
  if hits then
    for _, h in ipairs(hits) do if h.kind == "solid" and h.nx ~= 0 then hit_wall = true end end
  end
  if hit_wall then self.vx = 0 end

  local dy = self.vy * dt
  nx, ny, hits = self.world:move(self.body, 0, dy, self.drop_t > 0)
  -- corner correction: bumping a ceiling corner while rising nudges sideways around it
  if hits and dy < 0 and c.corner_correction > 0 then
    local blocked_up = false
    for _, h in ipairs(hits) do if h.ny == 1 then blocked_up = true end end
    if blocked_up then
      for push = 1, c.corner_correction do
        local moved = false
        for _, dir in ipairs({ self.facing, -self.facing }) do
          local tx = self.x + dir * push
          if self.world:free(tx, self.y + dy, self.w, self.h, c.mask, self.body) then
            self.world:set_rect(self.body, tx, self.y)
            nx, ny, hits = self.world:move(self.body, 0, dy)
            moved = true
            break
          end
        end
        if moved then break end
      end
    end
  end
  self.x, self.y = nx, ny
  self.hits = hits

  -- ground / ceiling
  local ground, ceiling = false, false
  if hits then
    for _, h in ipairs(hits) do
      if h.kind == "solid" then
        if h.ny == -1 then ground = true end
        if h.ny == 1 then ceiling = true end
      end
    end
  end
  if ground then self.vy = 0 end
  if ceiling and self.vy < 0 then self.vy = 0 end
  self.was_ground = self.on_ground
  self.on_ground = ground or (self.vy >= 0 and self.world:grounded(self.body))
  if self.on_ground and not self.was_ground then self.landed = true end

  -- state
  if self.wall ~= 0 then self.state = "wall"
  elseif not self.on_ground then self.state = self.vy < 0 and "jump" or "fall"
  elseif math.abs(self.vx) > 5 then self.state = "run"
  else self.state = "idle" end
end

---Position interpolated for drawing.
function P:position(alpha)
  alpha = alpha or moon.sys.alpha()
  return self.prev_x + (self.x - self.prev_x) * alpha, self.prev_y + (self.y - self.prev_y) * alpha
end

function P:teleport(x, y)
  self.x, self.y, self.prev_x, self.prev_y, self.vx, self.vy = x, y, x, y, 0, 0
  self.world:set_rect(self.body, x, y)
end

function P:destroy()
  self.world:remove(self.body)
end

M.Controller = P
return M
