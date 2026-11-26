-- moon.feel — game feel ("juice") toolkit: hitstop, slow motion, hit flash, camera kick and zoom
-- punch, floating text, afterimages and impact frames. Updated automatically every tick once loaded.
--
--   local feel = moon.feel
--   feel.hitstop(6, attacker, victim)      -- freeze just these two for 6 ticks
--   if feel.frozen(enemy) then return end    -- in the enemy's update (call feel.thaw(obj) once per tick)
--   feel.slowmo(0.25, 0.4, 0.3)              -- 25% speed for 0.4 s, ease back over 0.3 s
--   local gdt = feel.dt(dt)                  -- gameplay dt with slow motion applied
--   feel.flash(enemy, 0.08)                  -- white flash; draw with feel.draw_flashed(enemy, fn)
--   feel.kick(-1, 0, 4); feel.zoom(0.06)     -- push the view, punch the zoom
--   feel.popup("128", x, y, { color = "gold", size = 20 })
--   feel.ghost(img, qx, qy, qw, qh, x, y, sx, sy, ox, oy, 0x73eff7ff, 0.25)   -- afterimage
--   feel.impact(3)                           -- 3 ticks of black-and-white impact frames

local M = {
  time_scale = 1,       -- current gameplay speed (read via feel.dt)
  global_stop = 0,      -- ticks of whole-world hitstop
  kick_x = 0, kick_y = 0,
  zoom_amount = 0,
  impact_ticks = 0,
  popups = {}, ghosts = {},
  slow = nil,
}

-- ---------------------------------------------------------------------------- hitstop
---Freeze objects for `ticks` (each object keeps its own counter in obj.hitstop). With no objects,
---the whole world stops (feel.world_frozen()).
function M.hitstop(ticks, ...)
  local n = select("#", ...)
  if n == 0 then
    M.global_stop = math.max(M.global_stop, ticks)
    return
  end
  for i = 1, n do
    local o = select(i, ...)
    if o then o.hitstop = math.max(o.hitstop or 0, ticks) end
  end
end

---True while the object is frozen.
function M.frozen(obj)
  return (obj.hitstop or 0) > 0 or M.global_stop > 0
end

---Count down an object's freeze; call once per tick per object. Returns true if it is still frozen.
function M.thaw(obj)
  if (obj.hitstop or 0) > 0 then
    obj.hitstop = obj.hitstop - 1
    return true
  end
  return M.global_stop > 0
end

function M.world_frozen() return M.global_stop > 0 end

-- ---------------------------------------------------------------------------- slow motion
---Slow gameplay to `scale` for `hold` seconds (real time), then ease back to 1 over `recover` seconds.
---A stronger (smaller) scale overrides a weaker one.
function M.slowmo(scale, hold, recover)
  if M.slow and M.slow.scale < scale and M.slow.t < M.slow.hold then return end
  M.slow = { scale = scale, hold = hold or 0.3, recover = recover or 0.25, t = 0 }
  M.time_scale = scale
end

---Gameplay delta time with slow motion applied.
function M.dt(dt) return dt * M.time_scale end

-- ---------------------------------------------------------------------------- flash
---Flash an object (drawn with feel.draw_flashed). color is 0xRRGGBBAA (default white).
function M.flash(obj, seconds, color)
  obj.flash_t, obj.flash_len, obj.flash_color = seconds, seconds, color or 0xffffffff
end

---Current flash amount 0..1 of an object (advance with feel.flash_update(obj, dt)).
function M.flash_amount(obj)
  if not obj.flash_t or obj.flash_t <= 0 then return 0 end
  return math.min(1, obj.flash_t / obj.flash_len * 1.5)
end

function M.flash_update(obj, dt)
  if obj.flash_t and obj.flash_t > 0 then obj.flash_t = obj.flash_t - dt end
end

local flash_shader
---Shared shader: mixes sprite color toward `flash.rgb` by `flash.a`, keeping the sprite's alpha.
function M.flash_shader()
  if not flash_shader then
    flash_shader = moon.gfx.shader([[
uniform vec4 flash;
vec4 effect(vec4 color, sampler2D tex, vec2 uv, vec2 px) {
  vec4 c = texture(tex, uv) * color;
  return vec4(mix(c.rgb, flash.rgb, flash.a), c.a);
}]])
  end
  return flash_shader
end

---Draw with the object's flash applied (or `amount`/`color` given explicitly).
function M.draw_flashed(obj, fn, amount, color)
  local a = amount or M.flash_amount(obj)
  if a <= 0 then return fn() end
  local c = color or obj.flash_color or 0xffffffff
  local sh = M.flash_shader()
  moon.gfx.set_shader(sh)
  sh:send("flash", ((c >> 24) & 255) / 255, ((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255, a)
  fn()
  moon.gfx.set_shader()
end

-- ---------------------------------------------------------------------------- camera
---Push the view by (dx, dy) pixels; it springs back. Use with feel.offset().
function M.kick(dx, dy, strength)
  local s = strength or 1
  M.kick_x = M.kick_x + dx * s
  M.kick_y = M.kick_y + dy * s
end

---Current view offset from kicks (add to your camera translation).
function M.offset() return M.kick_x, M.kick_y end

---Zoom punch: adds `amount` (e.g. 0.05 = 5%) that decays back to 0.
function M.zoom(amount)
  M.zoom_amount = math.max(M.zoom_amount, amount)
end

function M.zoom_factor() return 1 + M.zoom_amount end

-- ---------------------------------------------------------------------------- impact frames
---Black-and-white silhouette frames for big moments (the game reads feel.impact_active()).
function M.impact(ticks) M.impact_ticks = math.max(M.impact_ticks, ticks) end
function M.impact_active() return M.impact_ticks > 0 end

-- ---------------------------------------------------------------------------- popups
---Floating text in world coordinates. opts: color, size, life, rise, pop (scale-in), outline, wobble.
function M.popup(text, x, y, opts)
  opts = opts or {}
  M.popups[#M.popups + 1] = {
    text = tostring(text), x = x, y = y, vy = -(opts.rise or 40), t = 0, life = opts.life or 0.7,
    color = opts.color or 0xffffffff, size = opts.size or 10, pop = opts.pop ~= false,
    outline = opts.outline or 0x1a1c2cff, vx = opts.vx or 0,
  }
end

function M.draw_popups()
  local g = moon.gfx
  for _, p in ipairs(M.popups) do
    local k = p.t / p.life
    local s = p.size
    if p.pop and p.t < 0.08 then s = s * (1.6 - p.t / 0.08 * 0.6) end
    local a = k > 0.7 and (1 - (k - 0.7) / 0.3) or 1
    local col = (p.color & 0xffffff00) | math.floor(((p.color & 255) / 255) * a * 255)
    local out = (p.outline & 0xffffff00) | math.floor(a * 200)
    local w = g.text_size(p.text, nil, s)
    local x, y = math.floor(p.x - w / 2), math.floor(p.y)
    g.print(p.text, x, y, { size = s, color = col, outline = out })
  end
end

-- ---------------------------------------------------------------------------- afterimages
---Leave a fading copy of a sprite frame (drawn additively by feel.draw_ghosts).
function M.ghost(img, qx, qy, qw, qh, x, y, sx, sy, ox, oy, color, life)
  M.ghosts[#M.ghosts + 1] = { img = img, qx = qx, qy = qy, qw = qw, qh = qh, x = x, y = y, sx = sx, sy = sy, ox = ox, oy = oy,
    color = color or 0x73eff7ff, life = life or 0.25, t = 0 }
end

function M.draw_ghosts()
  local g = moon.gfx
  if #M.ghosts == 0 then return end
  g.blend("add")
  local sh = M.flash_shader()
  g.set_shader(sh)
  for _, gh in ipairs(M.ghosts) do
    local a = 1 - gh.t / gh.life
    local c = gh.color
    sh:send("flash", ((c >> 24) & 255) / 255, ((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255, 1)
    g.set_color(g.rgba(1, 1, 1, a * 0.55))
    g.draw_quad(gh.img, gh.qx, gh.qy, gh.qw, gh.qh, gh.x, gh.y, 0, gh.sx, gh.sy, gh.ox, gh.oy)
  end
  g.set_shader()
  g.blend("alpha")
  g.set_color("white")
end

-- ---------------------------------------------------------------------------- update
---Advance timers (real time). Called every tick by boot.lua once this module is loaded.
function M.update(dt)
  if M.global_stop > 0 then M.global_stop = M.global_stop - 1 end
  if M.impact_ticks > 0 then M.impact_ticks = M.impact_ticks - 1 end
  local s = M.slow
  if s then
    s.t = s.t + dt
    if s.t <= s.hold then
      M.time_scale = s.scale
    elseif s.t <= s.hold + s.recover then
      local k = (s.t - s.hold) / s.recover
      M.time_scale = s.scale + (1 - s.scale) * (k * k * (3 - 2 * k))
    else
      M.time_scale = 1
      M.slow = nil
    end
  end
  local spring = math.exp(-18 * dt)
  M.kick_x, M.kick_y = M.kick_x * spring, M.kick_y * spring
  M.zoom_amount = M.zoom_amount * math.exp(-10 * dt)
  if M.zoom_amount < 0.001 then M.zoom_amount = 0 end
  local j = 0
  for i = 1, #M.popups do
    local p = M.popups[i]
    p.t = p.t + dt
    p.y = p.y + p.vy * dt
    p.x = p.x + p.vx * dt
    p.vy = p.vy * math.exp(-4 * dt)
    if p.t < p.life then
      j = j + 1
      M.popups[j] = p
    end
  end
  for i = j + 1, #M.popups do M.popups[i] = nil end
  j = 0
  for i = 1, #M.ghosts do
    local gh = M.ghosts[i]
    gh.t = gh.t + dt
    if gh.t < gh.life then
      j = j + 1
      M.ghosts[j] = gh
    end
  end
  for i = j + 1, #M.ghosts do M.ghosts[i] = nil end
end

---Clear all effects (scene change).
function M.reset()
  M.time_scale, M.global_stop, M.kick_x, M.kick_y, M.zoom_amount, M.impact_ticks = 1, 0, 0, 0, 0, 0
  M.popups, M.ghosts, M.slow = {}, {}, nil
end

return M
