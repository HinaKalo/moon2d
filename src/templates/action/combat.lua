-- Shared fight rules: the movesets (frame data) and hit resolution between fighters.
-- Boxes are {x, y, w, h} from the fighter's feet, facing right; frames are 0-based.
local action = moon.action
local M = {}

local function frames(n, sec) local t = {} for i = 1, n do t[i] = sec end return t end

M.hero_moves = action.moveset({
  jab = { durations = frames(7, 0.04), tags = { "light" },
    hits = { { frame = 2, frames = 2, box = { 4, -22, 18, 10 }, damage = 2, knock = 40, stun = 0.3 } },
    cancel = { hit = 3, whiff = 5 }, motion = { { 0, 2, 40 } } },
  jab2 = { durations = frames(7, 0.04), tags = { "light" },
    hits = { { frame = 2, frames = 2, box = { 4, -22, 20, 10 }, damage = 2, knock = 50, stun = 0.32 } },
    cancel = { hit = 3, whiff = 5 }, motion = { { 0, 2, 40 } } },
  kick = { durations = frames(9, 0.05), tags = { "light", "finisher" },
    hits = { { frame = 3, frames = 3, box = { 2, -18, 26, 12 }, damage = 4, knock = 170, lift = 120, stun = 0.6, big = true } },
    cancel = { hit = 7, whiff = 8 }, motion = { { 0, 3, 70 } } },
  smash = { durations = frames(11, 0.05), tags = { "heavy" }, armor = { 2, 5 },
    hits = { { frame = 5, frames = 2, box = { -4, -30, 34, 30 }, damage = 6, knock = 220, lift = 160, stun = 0.8, big = true } },
    cancel = { hit = 9, whiff = 10 }, motion = { { 3, 5, 60 } } },
  air_kick = { durations = frames(8, 0.05), tags = { "air" },
    hits = { { frame = 2, frames = 4, box = { 0, -16, 22, 16 }, damage = 3, knock = 120, lift = 40, stun = 0.5 } },
    cancel = { hit = 6, whiff = 7 } },
  dodge = { durations = frames(8, 0.035), tags = { "dodge" }, invuln = { 0, 5 }, motion = { { 0, 6, 200 } } },
  hurt = { durations = frames(4, 0.06), tags = { "hurt" } },
})

M.thug_moves = action.moveset({
  punch = { durations = { 0.12, 0.12, 0.12, 0.06, 0.06, 0.12, 0.12 }, tags = { "attack" },
    hits = { { frame = 3, frames = 2, box = { 4, -22, 18, 10 }, damage = 1, knock = 90, stun = 0.4 } },
    motion = { { 3, 4, 60 } } },
  hurt = { durations = frames(4, 0.06), tags = { "hurt" } },
})

---The hurtbox of a fighter (feet origin).
function M.hurtbox(e) return e.x - 6, e.y - 28, 12, 28 end

---Apply one hit from attacker `a` to target `t`.
local function land(a, h, t)
  if t._runner:invulnerable() then
    if t.on_dodged then t:on_dodged(a) end
    return
  end
  a._runner:connect("hit")
  t:damage(h.damage, a)
  if t._dead then return end
  local armored = t._runner:armored()
  if not armored then
    t.vel.x = a.facing * h.knock
    if h.lift then t.vel.y = -h.lift end
    t.stun = h.stun
    t._runner:play("hurt")
  end
  t.flash = 0.1
  if a.on_hit then a:on_hit(t, h) end
  moon.effects.burst(h.big and "impact" or "hit", h.big and 14 or 6, (a.x + t.x) / 2, t.y - 18)
  moon.feel.popup(tostring(h.damage), t.x, t.y - 34, { color = h.big and 0xffcd75ff or 0xf4f4f4ff })
  local cam = moon.app.current().camera
  if cam and h.big then cam:shake(2, 0.15) end
end

---Every active hit of every fighter against the fighters of the other team (once per hit).
function M.resolve(world)
  local fighters = world:tagged("fighter")
  for _, a in ipairs(fighters) do
    if not a._dead and a._runner then
      for _, h in ipairs(a._runner:active_hits()) do
        local hx, hy, hw, hh = action.world_box(h.box, a.x, a.y, a.facing)
        for _, t in ipairs(fighters) do
          if t.team ~= a.team and not t._dead and t._runner then
            local tx, ty, tw, th = M.hurtbox(t)
            if action.overlap(hx, hy, hw, hh, tx, ty, tw, th) and a._runner:register(h, t.id) then land(a, h, t) end
          end
        end
      end
    end
  end
end

---Debug: the active hit boxes (red) and hurtboxes (blue).
function M.draw_boxes(world)
  local g = moon.gfx
  for _, a in ipairs(world:tagged("fighter")) do
    if a._runner then
      g.set_color(0x41a6f6a0)
      g.rect("line", M.hurtbox(a))
      g.set_color(0xff0000c0)
      for _, h in ipairs(a._runner:active_hits()) do g.rect("line", action.world_box(h.box, a.x, a.y, a.facing)) end
    end
  end
  g.set_color("white")
end

return M
