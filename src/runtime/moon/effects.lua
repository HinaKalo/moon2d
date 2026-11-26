-- moon.effects — fire-and-forget visuals in world space: one-shot animations from moon.assets and
-- particle bursts from named emitters. moon.app updates and draws them in scenes with a world;
-- elsewhere call moon.effects.update(dt) and moon.effects.draw() yourself.
--
--   moon.effects.play("fx.slash", x, y, { flip = true, scale = 1.5, rotation = 0.3 })   -- plays once
--   moon.effects.emitter("sparks", { life = { 0.2, 0.4 }, speed = { 60, 140 }, color = 0xffe066ff })
--   moon.effects.burst("sparks", 12, x, y, { angle = math.pi, spread = 0.8 })            -- aimed burst
--
-- play() uses the key's animation definition (Aseprite tags or a .anim.lua sheet) with its
-- per-frame durations; opts.anim picks a tag (default: the first), opts.speed scales time,
-- opts.ox/oy set the pivot (default: frame center), opts.color tints, opts.on_done runs at the end.

local M = { active = {}, emitters = {}, order = {} }

local function first_anim(def)
  local first
  for name in pairs(def.anims) do if not first or name < first then first = name end end
  return first
end

---Play an animation once at (x, y). Returns the effect (fields x, y can be moved while it plays).
function M.play(key, x, y, opts)
  opts = opts or {}
  local def = moon.assets.anim_def(key)
  if not def then error("effects: no animation '" .. tostring(key) .. "' in assets", 2) end
  local name = opts.anim or first_anim(def)
  local a = def.anims[name]
  if not a then error("effects: '" .. key .. "' has no animation '" .. tostring(name) .. "'", 2) end
  local fx = {
    def = def, a = a, index = 1, t = 0, x = x, y = y, speed = opts.speed or 1,
    flip = opts.flip, scale = opts.scale or 1, rotation = opts.rotation or 0,
    ox = opts.ox, oy = opts.oy, color = opts.color, on_done = opts.on_done, follow = opts.follow,
  }
  M.active[#M.active + 1] = fx
  return fx
end

---Define (or redefine) a named emitter from a moon.fx.particles definition.
function M.emitter(name, def)
  local e = moon.fx.particles(def)
  e:stop()
  if not M.emitters[name] then M.order[#M.order + 1] = name end
  M.emitters[name] = e
  return e
end

---Spawn n particles of a named emitter at (x, y); opts.angle / opts.spread aim this burst only.
function M.burst(name, n, x, y, opts)
  local e = M.emitters[name]
  if not e then error("effects: no emitter '" .. tostring(name) .. "' (moon.effects.emitter)", 2) end
  e:emit(n, x, y, opts and opts.angle, opts and opts.spread)
end

function M.update(dt)
  local list = M.active
  local j = 0
  for i = 1, #list do
    local fx = list[i]
    local done = false
    if fx.follow then fx.x, fx.y = fx.follow.x + (fx.dx or 0), fx.follow.y + (fx.dy or 0) end
    fx.t = fx.t + dt * fx.speed
    while fx.t >= fx.a.durations[fx.index] do
      fx.t = fx.t - fx.a.durations[fx.index]
      fx.index = fx.index + 1
      if fx.index > #fx.a.frames then
        done = true
        break
      end
    end
    if done then
      if fx.on_done then fx.on_done(fx) end
    else
      j = j + 1
      list[j] = fx
    end
  end
  for i = j + 1, #list do list[i] = nil end
  for _, name in ipairs(M.order) do M.emitters[name]:update(dt) end
end

function M.draw()
  local g = moon.gfx
  for _, fx in ipairs(M.active) do
    local frame = fx.a.frames[fx.index]
    local f = fx.def.sheet.frames[frame]
    if f then
      local fw, fh = fx.def.sheet.fw or f.w, fx.def.sheet.fh or f.h
      local sx = fx.scale * (fx.flip and -1 or 1)
      if fx.color then g.set_color(fx.color) end
      fx.def.sheet:draw(frame, fx.x, fx.y, fx.rotation, sx, fx.scale, fx.ox or fw / 2, fx.oy or fh / 2)
      if fx.color then g.set_color("white") end
    end
  end
  for _, name in ipairs(M.order) do M.emitters[name]:draw() end
end

---Remove every playing effect and particle (emitter definitions stay).
function M.clear()
  M.active = {}
  for _, name in ipairs(M.order) do M.emitters[name]:clear() end
end

return M
