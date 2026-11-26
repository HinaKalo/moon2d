-- Sprite sheets from assets/manifest.lua (generated from the asset catalog): every animation is a
-- horizontal strip with per-frame durations, a pivot (feet) and cue frames (accent = impact frame).
local M = {}

local manifest = require("assets.manifest")
M.manifest = manifest

local cache = {}

---Load an actor's animations: returns { anims = {name = meta + img}, name, weapon }.
function M.actor(key)
  if cache[key] then return cache[key] end
  local src = manifest.actors[key]
  local a = { key = key, name = src.name, weapon = src.weapon, anims = {} }
  for name, meta in pairs(src.anims) do
    local m = {}
    for k, v in pairs(meta) do m[k] = v end
    m.img = moon.gfx.image(meta.file)
    m.total = 0
    for _, d in ipairs(meta.durations) do m.total = m.total + d end
    a.anims[name] = m
  end
  cache[key] = a
  return a
end

---Frame index (0-based) of a looping/non-looping animation after `t` seconds.
function M.frame_at(anim, t, loop)
  if loop ~= false and anim.total > 0 then t = t % anim.total end
  local acc = 0
  for i, d in ipairs(anim.durations) do
    acc = acc + d
    if t < acc then return i - 1 end
  end
  return #anim.durations - 1
end

---Draw frame `f` of `anim` with its pivot at (x, y). facing -1 mirrors. scale optional.
function M.draw(anim, f, x, y, facing, scale, rot)
  scale = scale or 1
  moon.gfx.draw_quad(anim.img, f * anim.w, 0, anim.w, anim.h, x, y, rot or 0, scale * (facing or 1), scale, anim.pivot[1], anim.pivot[2])
end

---Leave an afterimage of the given frame (moon.feel ghost).
function M.ghost(anim, f, x, y, facing, scale, color, life)
  scale = scale or 1
  moon.feel.ghost(anim.img, f * anim.w, 0, anim.w, anim.h, x, y, scale * (facing or 1), scale, anim.pivot[1], anim.pivot[2], color, life)
end

-- ---------------------------------------------------------------------------- one-shot VFX strips
local fx_imgs = {}
function M.fx(name)
  local meta = manifest.fx[name]
  assert(meta, "unknown fx " .. tostring(name))
  if not fx_imgs[name] then fx_imgs[name] = moon.gfx.image(meta.file) end
  return meta, fx_imgs[name]
end

return M
