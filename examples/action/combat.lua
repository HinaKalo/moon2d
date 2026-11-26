-- Shared actor physics and hit resolution. Every hit in the game goes through combat.resolve, which
-- decides the outcome (perfect dodge, deflect 弹刀, guard, armor, hit, posture break) and fires the
-- whole feedback stack: hitstop, flash, sparks, ink, arcs, qi rings, camera kick/zoom, sound, numbers.
local action = moon.action
local feel = moon.feel
local vfx = require("vfx")
local sprites = require("sprites")

local M = {}

M.GROUND = 190
M.LEFT, M.RIGHT = 24, 1128
M.GRAVITY = 1000
M.CEILING = 62

local game          -- set by M.setup: { sfx, hud, cam, chroma(), enemies, player, rng }
function M.setup(g) game = g end

local function approach(v, t, d)
  if v < t then return math.min(v + d, t) end
  return math.max(v - d, t)
end

-- ============================================================================ actors
---Create an actor. opts: key (sprite set), x, facing, hp, posture, scale, team, moveset.
function M.actor(opts)
  local a = {
    key = opts.key, sprites = sprites.actor(opts.key), x = opts.x or 100, y = M.GROUND, vx = 0, vy = 0,
    facing = opts.facing or 1, on_ground = true, scale = opts.scale or 1, team = opts.team or "enemy",
    hp = opts.hp or 50, max_hp = opts.hp or 50, posture = 0, max_posture = opts.posture or 40,
    hw = 7, hh = 42, state = "free", stun = 0, anim = "idle", anim_t = 0, hang_t = 0, friction = 900,
    hitstop = 0, flash_t = 0, flash_len = 1, alive = true, juggle = 0, broken_t = 0, recover_t = 0,
  }
  if opts.moveset then a.runner = action.runner(opts.moveset, a) end
  return a
end

function M.hurtbox(a)
  local s = a.scale
  return a.x - a.hw * s, a.y - a.hh * s, a.hw * 2 * s, a.hh * s
end

function M.hitbox(a, h)
  return action.world_box(h.box, a.x, a.y, a.facing, a.scale)
end

---Physics step: root motion, gravity (with juggle hang), walls, ground.
function M.physics(a, dt)
  local mx, my
  if a.runner and a.runner.move then mx, my = a.runner:motion() end
  if mx then a.vx = mx * a.facing * (a.motion_scale or 1) end
  if my then a.vy = my end
  local grav = M.GRAVITY * (a.gravity_scale or 1)
  if a.hang_t > 0 then
    a.hang_t = a.hang_t - dt
    grav = grav * 0.12
    if a.vy > 60 then a.vy = 60 end
  end
  if not a.on_ground or a.vy < 0 then
    a.vy = a.vy + grav * dt
    a.on_ground = false
  end
  a.x = a.x + a.vx * dt
  a.y = a.y + a.vy * dt
  -- ceiling: fighters stay on screen
  if a.y < M.CEILING then
    a.y = M.CEILING
    if a.vy < 0 then a.vy = 0 end
  end
  -- walls: knocked into a wall at speed bounces back with an impact
  if a.x < M.LEFT or a.x > M.RIGHT then
    local side = a.x < M.LEFT and -1 or 1
    a.x = side < 0 and M.LEFT or M.RIGHT
    if math.abs(a.vx) > 260 and a.state ~= "free" and a.team == "enemy" then
      a.vx = -a.vx * 0.45
      vfx.strip("blunt_impact", a.x, a.y - 22, { facing = -side, scale = 0.8 })
      vfx.dust_puff(a.x, a.y - 20, 8)
      if game then game.sfx("hit", { pitch = 0.7, volume = 0.6 }) end
      feel.hitstop(4, a)
    else
      a.vx = 0
    end
  end
  if a.y >= M.GROUND then
    local impact = a.vy
    a.y, a.vy = M.GROUND, 0
    if not a.on_ground then
      a.on_ground = true
      if a.on_land then a:on_land(impact) end
    end
  end
  if a.on_ground and not mx then a.vx = approach(a.vx, 0, a.friction * dt) end
end

---Keep grounded actors from overlapping (soft push).
function M.separate(list)
  for i = 1, #list do
    for j = i + 1, #list do
      local a, b = list[i], list[j]
      if a.alive and b.alive and not a.ghosting and not b.ghosting and math.abs(a.y - b.y) < 30 then
        local min = (a.hw * a.scale + b.hw * b.scale) * 1.4
        local dx = b.x - a.x
        if math.abs(dx) < min then
          local push = (min - math.abs(dx)) * 0.5
          local s = dx >= 0 and 1 or -1
          if dx == 0 then s = (i % 2 == 0) and 1 or -1 end
          a.x = a.x - s * push * (a.heavy and 0.2 or 0.5)
          b.x = b.x + s * push * (b.heavy and 0.2 or 0.5)
        end
      end
    end
  end
end

-- ============================================================================ hit resolution
local function contact_point(att, h, vic)
  local hx, hy, hw, hh = M.hitbox(att, h)
  local vx, vy, vw, vh = M.hurtbox(vic)
  local x0, x1 = math.max(hx, vx), math.min(hx + hw, vx + vw)
  local y0, y1 = math.max(hy, vy), math.min(hy + hh, vy + vh)
  return (x0 + x1) / 2, (y0 + y1) / 2
end
M.contact_point = contact_point

---Strength-scaled camera + post feedback.
local function punch(dir, h, scale)
  scale = scale or 1
  feel.kick(dir * (h.kick or 2) * scale, (h.kick_y or 0) * scale, 1)
  if game.cam then game.cam:add_trauma((h.shake or 0.12) * scale) end
  if h.zoom then feel.zoom(h.zoom * scale) end
  if h.chroma then game.chroma(h.chroma * scale) end
end

local function hit_fx(att, h, vic, cx, cy, crit)
  local dir = att.facing
  local kind = h.kind or "palm"
  if kind == "blade" then
    vfx.strip("armor_hit", cx, cy, { facing = dir, scale = crit and 1.1 or 0.75, rot = (math.random() - 0.5) * 0.8 })
    vfx.spark_burst(cx, cy, dir, crit and 26 or 12)
    vfx.ink_burst(cx, cy, dir, crit and 30 or 10)
  else
    vfx.strip("blunt_impact", cx, cy, { facing = dir, scale = crit and 1.1 or 0.7 })
    vfx.ring(cx, cy, crit and 34 or 20, 0xb8f4ffff, 0.2, 3)
    vfx.qi:emit(crit and 22 or 10, cx, cy)
    vfx.spark_burst(cx, cy, dir, crit and 14 or 6, 1.6)
    vfx.ink_burst(cx, cy, dir, crit and 16 or 4)
  end
  if h.big then
    vfx.leaves:emit(8, cx + math.random(-80, 80), cy - 120)
    vfx.embers:emit(16, cx, cy)
  end
  if math.random() < 0.5 then vfx.stain(vic.x + dir * math.random(4, 18), M.GROUND, 6) end
end

---Damage number popup.
local function number(vic, dmg, crit, color)
  feel.popup(tostring(math.floor(dmg + 0.5)), vic.x + math.random(-6, 6), vic.y - vic.hh * vic.scale - 6,
    { size = crit and 20 or (dmg >= 15 and 15 or 10), color = color or (crit and 0xffcd75ff or 0xffffffff), rise = crit and 55 or 40, life = crit and 0.9 or 0.6 })
end

---Apply posture damage; returns true if this broke the posture.
local function posture_hit(vic, amount)
  if vic.state == "broken" or vic.state == "dead" then return false end
  vic.posture = math.min(vic.max_posture, vic.posture + amount)
  vic.recover_t = 1.6
  if vic.posture >= vic.max_posture then
    vic.posture = vic.max_posture
    return true
  end
  return false
end

---Break an enemy's posture: long stagger, executable.
function M.break_posture(vic, dir)
  vic.state = "broken"
  vic.broken_t = vic.boss and 2.8 or 2.4
  if vic.runner then vic.runner:stop() end
  vic.vx = dir * 120
  feel.flash(vic, 0.25, 0xffcd75ff)
  feel.popup("破势!", vic.x, vic.y - vic.hh * vic.scale - 22, { size = 20, color = 0xffcd75ff, life = 1.1 })
  vfx.strip("holy_pulse", vic.x, vic.y - 22, { scale = 1.2 * vic.scale })
  vfx.embers:emit(30, vic.x, vic.y - 20)
  feel.slowmo(0.35, 0.12, 0.25)
  game.sfx("magic", { pitch = 1.2, volume = 0.7 })
  game.hud.callout_small("破势  BREAK")
end

---Resolve hit `h` from `att` onto `vic` at the current frame.
function M.resolve(att, h, vic)
  local dir = att.facing
  local cx, cy = contact_point(att, h, vic)

  -- 1. the player avoids it: perfect dodge or deflect (handled by the player module)
  if vic.incoming then
    local outcome = vic:incoming(att, h, cx, cy)
    if outcome then return outcome end
  end
  if vic.runner and vic.runner:invulnerable() then return "miss" end

  -- 2. guarding enemy blocks light hits from the front
  local front = (att.x - vic.x) * vic.facing > 0
  if vic.guarding and front and not h.breaker and vic.state == "free" then
    att.runner:connect("block")
    feel.hitstop(4, att, vic)
    vfx.strip("shield_block", cx, cy, { facing = -vic.facing, scale = 0.8 })
    vfx.spark_burst(cx, cy, -dir, 10)
    game.sfx("block", { pitch = 1 + math.random() * 0.15, volume = 0.8 })
    vic.vx = dir * 70
    feel.popup("格", cx, cy - 10, { size = 12, color = 0x94b0c2ff, life = 0.4 })
    if posture_hit(vic, (h.posture or 8) * 0.6) then M.break_posture(vic, dir) end
    vic.block_flash = 0.12
    return "blocked"
  end

  -- 3. damage
  local crit = vic.state == "broken" or h.crit
  local dmg = (h.damage or 5) * (crit and 1.8 or 1) * (att.damage_mult or 1)
  vic.hp = vic.hp - dmg
  att.runner:connect("hit")
  if att.on_hit then att:on_hit(h, vic, dmg) end
  number(vic, dmg, crit, vic.team == "player" and 0xff6b6bff or nil)
  hit_fx(att, h, vic, cx, cy, crit)
  punch(dir, h, crit and 1.4 or 1)
  local stop = (h.hitstop or 4) + (crit and 3 or 0)
  feel.hitstop(stop, att, vic)
  feel.flash(vic, crit and 0.12 or 0.08, vic.team == "player" and 0xff4060ff or 0xffffffff)
  game.sfx("hit", { pitch = (h.pitch or 1) * (0.92 + math.random() * 0.16), volume = math.min(1, 0.55 + dmg / 40) })

  if vic.hp <= 0 then
    vic.hp = 0
    if vic.on_death then vic:on_death(att, h) end
    return "kill"
  end

  -- 4. armor: big enemies shrug off light hits during their attacks
  if vic.runner and vic.runner:armored() and not h.breaker then
    feel.popup("霸体", vic.x, vic.y - vic.hh * vic.scale - 10, { size = 10, color = 0xef7d57ff, life = 0.4 })
    if posture_hit(vic, (h.posture or 5) * 0.5) then M.break_posture(vic, dir) end
    return "armored"
  end

  -- 5. reaction
  if vic.team == "enemy" and posture_hit(vic, h.posture or 5) and vic.state ~= "broken" then
    M.break_posture(vic, dir)
    return "break"
  end
  if vic.on_hurt then vic:on_hurt(att, h, dmg) end
  return "hit"
end

---Clash (弹刀): two active hitboxes met. Both recoil, sparks fly, the player gets a counter window.
function M.clash(p, e, ph, eh)
  local cx = (p.x + e.x) / 2
  local cy = math.min(p.y, e.y) - 26
  p.runner:stop()
  e.runner:stop()
  p.vx, e.vx = -p.facing * 160, -e.facing * (e.heavy and 60 or 180)
  feel.hitstop(10, p, e)
  feel.slowmo(0.3, 0.14, 0.22)
  feel.zoom(0.06)
  game.chroma(1.2)
  game.cam:add_trauma(0.35)
  vfx.strip("perfect_parry", cx, cy, { scale = 1.2 })
  vfx.ring(cx, cy, 40, 0xffe9a0ff, 0.25, 3)
  vfx.spark_burst(cx, cy, 1, 18, 1.4)
  vfx.spark_burst(cx, cy, -1, 18, 1.4)
  game.sfx("block", { pitch = 1.45, volume = 1 })
  game.sfx("hit", { pitch = 1.8, volume = 0.5 })
  feel.popup("弹刀!", cx, cy - 18, { size = 20, color = 0xffe9a0ff, life = 0.9 })
  e.state, e.stun = "hurt", 0.55
  e.anim, e.anim_t = "hit", 0
  if posture_hit(e, 22) then M.break_posture(e, p.facing) end
  if p.on_clash then p:on_clash(e) end
end

M.posture_hit = posture_hit
M.number = number
M.punch = punch
return M
