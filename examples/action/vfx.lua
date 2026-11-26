-- Combat visual effects: sprite-strip effects from the asset library, procedural sword arcs ("刀光"),
-- qi shockwave rings, sparks, ink droplets ("墨血") with ground stains, dust, rain and bamboo leaves.
local sprites = require("sprites")
local g = moon.gfx

local M = { strips = {}, arcs = {}, rings = {}, stains = {}, back = {} }

-- ---------------------------------------------------------------------------- particles
function M.init()
  M.sparks = moon.fx.particles({ max = 600, life = { 0.12, 0.32 }, speed = { 90, 260 }, spread = 1.1, damping = 5,
    size = { 4, 0 }, shape = "rect", rotate_to_velocity = true, colors = { 0xffffffff, 0xffe9a0ff, 0xef7d57ff, 0xb13e5300 }, blend = "add" })
  M.embers = moon.fx.particles({ max = 300, life = { 0.3, 0.8 }, speed = { 20, 90 }, spread = math.pi * 2, damping = 2, gravity = { 0, -20 },
    size = { 2, 0 }, colors = { 0xffcd75ff, 0xef7d57ff, 0xb13e5300 }, blend = "add" })
  M.ink = moon.fx.particles({ max = 500, life = { 0.35, 0.8 }, speed = { 60, 200 }, spread = 0.9, gravity = { 0, 420 }, damping = 1,
    size = { 3, 1 }, colors = { 0x5a0e1cff, 0x2a0610ff, 0x1a040a00 } })
  M.dust = moon.fx.particles({ max = 300, life = { 0.25, 0.6 }, speed = { 15, 70 }, angle = -math.pi / 2, spread = 2.2, gravity = { 0, -10 }, damping = 3,
    size = { 6, 1 }, colors = { 0x9aa5b8a0, 0x6b748800 } })
  M.qi = moon.fx.particles({ max = 400, life = { 0.2, 0.5 }, speed = { 30, 120 }, spread = math.pi * 2, damping = 4,
    size = { 3, 0 }, colors = { 0xb8f4ffff, 0x73eff7ff, 0x41a6f600 }, blend = "add" })
  M.leaves = moon.fx.particles({ max = 220, life = { 3, 5 }, speed = { 8, 25 }, angle = math.pi / 2, spread = 1.4, gravity = { 6, 14 },
    size = { 3, 2 }, shape = "rect", spin = { -4, 4 }, colors = { 0x4e8a5aff, 0x3b6e4aff, 0x2a503800 } })
  M.rain = moon.fx.particles({ max = 900, life = { 0.45, 0.6 }, speed = { 420, 520 }, angle = math.pi / 2 + 0.22, spread = 0.02,
    size = { 1, 1 }, shape = "rect", rotate_to_velocity = true, colors = { 0x9fb4d880, 0x9fb4d830 } })
  M.splash = moon.fx.particles({ max = 300, life = { 0.12, 0.25 }, speed = { 20, 50 }, angle = -math.pi / 2, spread = 1.6, gravity = { 0, 300 },
    size = { 1, 1 }, colors = { 0xb8c8e8a0, 0xb8c8e800 } })
end

-- ---------------------------------------------------------------------------- sprite strips
---Play a VFX strip from the library at (x, y). opts: facing, scale, rot, color, speed, front, add.
function M.strip(name, x, y, opts)
  opts = opts or {}
  local meta, img = sprites.fx(name)
  local s = { meta = meta, img = img, x = x, y = y, t = 0, facing = opts.facing or 1, scale = opts.scale or 1,
    rot = opts.rot or 0, color = opts.color or 0xffffffff, speed = opts.speed or 1, add = opts.add ~= false, follow = opts.follow }
  if opts.back then M.back[#M.back + 1] = s else M.strips[#M.strips + 1] = s end
  return s
end

-- ---------------------------------------------------------------------------- 刀光: sword arcs
---A crescent swept from angle a0 to a1 (radians, facing right; mirrored when facing < 0).
function M.arc(x, y, facing, radius, thickness, a0, a1, color, life)
  M.arcs[#M.arcs + 1] = { x = x, y = y, facing = facing, r = radius, th = thickness, a0 = a0, a1 = a1, color = color or 0xe8fbffff, life = life or 0.14, t = 0 }
end

---Expanding qi ring.
function M.ring(x, y, radius, color, life, width)
  M.rings[#M.rings + 1] = { x = x, y = y, r = radius, color = color or 0xb8f4ffff, life = life or 0.22, t = 0, w = width or 2 }
end

---Ink stain on the ground at x.
function M.stain(x, y, size)
  M.stains[#M.stains + 1] = { x = x, y = y, w = size * (1 + math.random()), h = size * 0.25, t = 0, life = 6 }
  if #M.stains > 40 then table.remove(M.stains, 1) end
end

-- ---------------------------------------------------------------------------- composite hits
---Sparks flying from a hit, direction `dir` (1 right / -1 left).
function M.spark_burst(x, y, dir, n, spread)
  M.sparks:set({ max = 600, life = { 0.12, 0.32 }, speed = { 90, 280 }, angle = dir > 0 and -0.15 or math.pi + 0.15, spread = spread or 1.3, damping = 5,
    size = { 4, 0 }, shape = "rect", rotate_to_velocity = true, colors = { 0xffffffff, 0xffe9a0ff, 0xef7d57ff, 0xb13e5300 }, blend = "add" })
  M.sparks:emit(n, x, y)
end

function M.ink_burst(x, y, dir, n)
  M.ink:set({ max = 500, life = { 0.35, 0.8 }, speed = { 60, 220 }, angle = dir > 0 and -0.5 or math.pi + 0.5, spread = 1.0, gravity = { 0, 420 }, damping = 1,
    size = { 3, 1 }, colors = { 0x7a1426ff, 0x3a0814ff, 0x1a040a00 } })
  M.ink:emit(n, x, y)
end

function M.dust_puff(x, y, n)
  M.dust:emit(n or 6, x, y)
end

-- ---------------------------------------------------------------------------- update / draw
local function age(list, dt, life_of)
  local j = 0
  for i = 1, #list do
    local e = list[i]
    e.t = e.t + dt
    if e.t < life_of(e) then
      j = j + 1
      list[j] = e
    end
  end
  for i = j + 1, #list do list[i] = nil end
end

local function strip_life(s)
  local total = 0
  for _ = 1, s.meta.frames do total = total + (s.meta.durations[1] or 0.06) end
  return total / s.speed
end

function M.update(dt)
  M.sparks:update(dt); M.embers:update(dt); M.ink:update(dt); M.dust:update(dt); M.qi:update(dt)
  M.leaves:update(dt); M.rain:update(dt); M.splash:update(dt)
  for _, s in ipairs(M.strips) do if s.follow then s.x, s.y = s.follow.x, s.follow.y end end
  age(M.strips, dt, strip_life)
  age(M.back, dt, strip_life)
  age(M.arcs, dt, function(a) return a.life end)
  age(M.rings, dt, function(r) return r.life end)
  age(M.stains, dt, function(s) return s.life end)
end

local function draw_strips(list)
  for _, s in ipairs(list) do
    local m = s.meta
    local f = math.min(m.frames - 1, math.floor(s.t * s.speed / (m.durations[1] or 0.06)))
    if s.add then g.blend("add") end
    g.set_color(s.color)
    g.draw_quad(s.img, f * m.w, 0, m.w, m.h, s.x, s.y, s.rot, s.scale * s.facing, s.scale, m.pivot[1], m.pivot[2])
    if s.add then g.blend("alpha") end
  end
  g.set_color("white")
end

function M.draw_back()
  draw_strips(M.back)
end

function M.draw_stains()
  for _, s in ipairs(M.stains) do
    local a = s.t > s.life - 1 and (s.life - s.t) or 1
    g.set_color(g.rgba(0.25, 0.03, 0.07, 0.55 * a))
    g.ellipse("fill", s.x, s.y, s.w, s.h)
  end
  g.set_color("white")
end

local function draw_arc(a)
  local k = a.t / a.life
  local alpha = 1 - k
  local grow = 1 + k * 0.15
  local r_out = a.r * grow
  local th = a.th * (1 - k * 0.6)
  local steps = 14
  local c = a.color
  local cr, cg, cb = ((c >> 24) & 255) / 255, ((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255
  -- the sweep reveals over the first 40% of the life, the tail fades
  local reveal = math.min(1, k / 0.35)
  local a_end = a.a0 + (a.a1 - a.a0) * reveal
  for i = 0, steps - 1 do
    local t0, t1 = i / steps, (i + 1) / steps
    local ang0 = a.a0 + (a_end - a.a0) * t0
    local ang1 = a.a0 + (a_end - a.a0) * t1
    -- thicker in the middle of the crescent, brighter toward the leading edge
    local w0 = th * math.sin(t0 * math.pi) + 0.5
    local w1 = th * math.sin(t1 * math.pi) + 0.5
    local f = a.facing
    local ox0, oy0 = math.cos(ang0) * r_out * f, math.sin(ang0) * r_out
    local ox1, oy1 = math.cos(ang1) * r_out * f, math.sin(ang1) * r_out
    local ix0, iy0 = math.cos(ang0) * (r_out - w0) * f, math.sin(ang0) * (r_out - w0)
    local ix1, iy1 = math.cos(ang1) * (r_out - w1) * f, math.sin(ang1) * (r_out - w1)
    g.set_color(g.rgba(cr, cg, cb, alpha * (0.35 + 0.65 * t1)))
    g.triangle("fill", a.x + ox0, a.y + oy0, a.x + ox1, a.y + oy1, a.x + ix1, a.y + iy1)
    g.triangle("fill", a.x + ox0, a.y + oy0, a.x + ix1, a.y + iy1, a.x + ix0, a.y + iy0)
  end
end

function M.draw_front()
  g.blend("add")
  for _, a in ipairs(M.arcs) do draw_arc(a) end
  for _, r in ipairs(M.rings) do
    local k = r.t / r.life
    local c = r.color
    g.set_color(g.rgba(((c >> 24) & 255) / 255, ((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255, (1 - k) * 0.9))
    g.line_width(math.max(1, r.w * (1 - k)))
    g.circle("line", r.x, r.y, r.r * (0.3 + k * 0.9))
  end
  g.line_width(1)
  g.blend("alpha")
  g.set_color("white")
  draw_strips(M.strips)
  M.ink:draw()
  M.sparks:draw()
  M.embers:draw()
  M.qi:draw()
  M.dust:draw()
end

function M.reset()
  M.strips, M.arcs, M.rings, M.stains, M.back = {}, {}, {}, {}, {}
  for _, e in ipairs({ M.sparks, M.embers, M.ink, M.dust, M.qi, M.splash }) do e:clear() end
end

return M
