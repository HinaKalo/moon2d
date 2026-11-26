-- Enemies: kungfu fighters from the same asset pack, each with its own moves and temper.
--   许绫 twin   双短刀  fast pokes, hops away
--   罗锦 shield 藤牌单刀 guards against light hits from the front — break it with heavy/launch/dash
--   韩岱 glaive 长柄刀  slow, super armor while swinging, an unblockable (危) cleave
--   梁震 boss   长枪    five patterns, second phase under half health
local action, feel = moon.action, moon.feel
local combat = require("combat")
local sprites = require("sprites")
local vfx = require("vfx")

local M = {}
local game

local ORANGE, RED = 0xffa040ff, 0xff3040ff

-- ============================================================================ move sets
local function twin_moves(anims)
  return action.moveset({
    stab = { anim = "quick", speed = 1.25, hits = { { frame = 4, frames = 2, box = { 2, -38, 40, 26 }, damage = 8, knock = 150, hitstop = 5, kind = "blade", shake = 0.2, parry_posture = 34 } },
      motion = { { 0, 4, 70 } } },
    flurry = { anim = "weapon_main", speed = 1.2, hits = { { frame = 7, frames = 2, box = { 0, -44, 58, 40 }, damage = 10, knock = 170, hitstop = 6, kind = "blade", shake = 0.25, parry_posture = 30 } },
      motion = { { 0, 6, 50 } } },
    hop = { anim = "dodge", speed = 1.4, motion = { { 0, 8, -230 } } },
    dart = { anim = "signature", speed = 1.35, hits = { { frame = 6, frames = 2, box = { -6, -40, 48, 30 }, damage = 9, knock = 160, hitstop = 5, kind = "blade", shake = 0.2, parry_posture = 30 } },
      motion = { { 1, 6, 280 }, { 7, 9, 60 } } },
    burst = { anim = "weapon_main", speed = 1.35, armor = { 0, 8 }, rage = true, hits = { { frame = 7, frames = 2, box = { 0, -44, 60, 40 }, damage = 11, knock = 180, hitstop = 6, kind = "blade", shake = 0.25, parry_posture = 36 } },
      motion = { { 0, 6, 60 } } },
  }, anims)
end

local function shield_moves(anims)
  return action.moveset({
    bash = { anim = "heavy", speed = 1.15, armor = { 3, 8 }, hits = { { frame = 7, frames = 2, box = { 4, -42, 46, 36 }, damage = 12, knock = 230, hitstop = 7, kind = "palm", shake = 0.3, parry_posture = 30 } },
      motion = { { 2, 7, 90 } } },
    cut = { anim = "weapon_main", speed = 1.1, hits = { { frame = 7, frames = 2, box = { 0, -46, 60, 42 }, damage = 11, knock = 170, hitstop = 6, kind = "blade", shake = 0.25, parry_posture = 26 } },
      motion = { { 0, 6, 40 } } },
    charge = { anim = "heavy", speed = 1.2, armor = { 2, 8 }, hits = { { frame = 7, frames = 2, box = { 4, -42, 46, 36 }, damage = 12, knock = 240, hitstop = 7, kind = "palm", shake = 0.3, parry_posture = 30 } },
      motion = { { 1, 7, 230 } } },
    burst = { anim = "heavy", speed = 1.3, armor = { 0, 8 }, rage = true, hits = { { frame = 7, frames = 2, box = { 4, -42, 48, 36 }, damage = 12, knock = 240, hitstop = 7, kind = "palm", shake = 0.3, parry_posture = 32 } },
      motion = { { 2, 7, 100 } } },
  }, anims)
end

local function glaive_moves(anims)
  return action.moveset({
    sweep = { anim = "weapon_main", speed = 0.9, armor = { 0, 9 }, hits = { { frame = 7, frames = 2, box = { -6, -48, 80, 44 }, damage = 16, knock = 250, hitstop = 8, kind = "blade", shake = 0.35, parry_posture = 40 } },
      motion = { { 3, 7, 60 } } },
    cleave = { anim = "weapon_signature", speed = 0.85, armor = { 0, 15 }, unblockable = true,
      hits = {
        { frame = 7, frames = 2, box = { -4, -62, 72, 64 }, damage = 14, knock = 120, hitstop = 7, kind = "blade", shake = 0.3, parry_posture = 40 },
        { frame = 14, frames = 2, box = { 0, -48, 96, 48 }, damage = 24, knock = 320, launch = 160, hitstop = 10, kind = "blade", shake = 0.5, unblockable = true } },
      motion = { { 12, 14, 120 } } },
    burst = { anim = "weapon_main", speed = 1.05, armor = { 0, 9 }, rage = true, hits = { { frame = 7, frames = 2, box = { -6, -48, 80, 44 }, damage = 16, knock = 250, hitstop = 8, kind = "blade", shake = 0.35, parry_posture = 40 } },
      motion = { { 3, 7, 60 } } },
  }, anims)
end

local function boss_moves(anims)
  return action.moveset({
    thrust = { anim = "quick", speed = 1.35, next = "thrust2", hits = { { frame = 4, frames = 2, box = { 0, -42, 66, 26 }, damage = 10, knock = 120, hitstop = 5, kind = "blade", shake = 0.2, parry_posture = 24 } },
      motion = { { 0, 4, 90 } } },
    thrust2 = { anim = "quick", speed = 1.5, next = "thrust3", hits = { { frame = 4, frames = 2, box = { 0, -42, 66, 26 }, damage = 10, knock = 120, hitstop = 5, kind = "blade", shake = 0.2, parry_posture = 24 } },
      motion = { { 0, 4, 90 } } },
    thrust3 = { anim = "weapon_main", speed = 1.2, hits = { { frame = 7, frames = 2, box = { -4, -48, 90, 44 }, damage = 16, knock = 260, hitstop = 8, kind = "blade", shake = 0.4, parry_posture = 40 } },
      motion = { { 0, 6, 70 } } },
    sweep = { anim = "weapon_main", speed = 1.0, armor = { 0, 9 }, hits = { { frame = 7, frames = 2, box = { -14, -48, 96, 46 }, damage = 18, knock = 280, hitstop = 8, kind = "blade", shake = 0.4, parry_posture = 40 } } },
    lunge = { anim = "signature", speed = 1.3, armor = { 0, 14 },
      hits = {
        { frame = 6, frames = 2, box = { -10, -46, 62, 46 }, damage = 14, knock = 160, hitstop = 6, kind = "palm", shake = 0.3, parry_posture = 30 },
        { frame = 13, frames = 2, box = { -10, -46, 66, 46 }, damage = 18, knock = 300, launch = 140, hitstop = 8, kind = "palm", shake = 0.4, parry_posture = 40 } },
      motion = { { 1, 8, 360 }, { 9, 14, 200 } } },
    storm = { anim = "weapon_signature", speed = 1.0, armor = { 0, 16 }, unblockable = true,
      hits = {
        { frame = 7, frames = 2, box = { -8, -66, 80, 68 }, damage = 16, knock = 140, hitstop = 8, kind = "blade", shake = 0.4, parry_posture = 40 },
        { frame = 14, frames = 2, box = { -4, -50, 110, 50 }, damage = 30, knock = 360, launch = 200, hitstop = 12, kind = "blade", shake = 0.6, unblockable = true } },
      motion = { { 12, 14, 150 } } },
    burst = { anim = "weapon_main", speed = 1.25, armor = { 0, 9 }, rage = true, hits = { { frame = 7, frames = 2, box = { -10, -48, 96, 46 }, damage = 18, knock = 300, hitstop = 9, kind = "blade", shake = 0.45, parry_posture = 40 } },
      motion = { { 0, 6, 80 } } },
    rise = { anim = "jump", first_frame = 3, last_frame = 9, speed = 1.0, next = "dive" },
    dive = { anim = "weapon_signature", first_frame = 0, last_frame = 8, speed = 1.6, hold = true, unblockable = true, motion = function(_, r) if r.frame >= 5 then return 0, 760 end return 0, -20 end },
    quake = { anim = "weapon_signature", first_frame = 9, last_frame = 19, speed = 1.3, unblockable = true,
      hits = { { frame = 9, frames = 2, box = { -100, -26, 200, 28 }, damage = 22, knock = 200, launch = 260, radial = true, hitstop = 9, kind = "palm", shake = 0.7, unblockable = true } } },
  }, anims)
end

M.TYPES = {
  twin = { key = "twin", hp = 70, posture = 45, speed = 130, range = 48, cooldown = { 0.4, 0.9 }, rage = 5, mid = { 70, 160, "dart" }, moves = twin_moves,
    pick = function(e) return game.rng:chance(0.6) and "stab" or "flurry" end },
  shield = { key = "shield", hp = 110, posture = 80, speed = 100, range = 50, cooldown = { 0.6, 1.2 }, guard = true, rage = 6, mid = { 70, 140, "charge" }, moves = shield_moves,
    pick = function(e) return game.rng:chance(0.5) and "bash" or "cut" end },
  glaive = { key = "glaive", hp = 170, posture = 100, speed = 85, range = 70, cooldown = { 0.8, 1.5 }, heavy = true, rage = 4, moves = glaive_moves,
    pick = function(e) return game.rng:chance(0.6) and "sweep" or "cleave" end },
  boss = { key = "boss", hp = 1100, posture = 300, speed = 95, range = 82, cooldown = { 0.5, 1.0 }, heavy = true, boss = true, scale = 1.25, rage = 4, moves = boss_moves,
    pick = function(e, dist)
      local r = game.rng
      if dist > 120 then return r:chance(0.5) and "lunge" or "rise" end
      local roll = r:float()
      if roll < 0.3 then return "thrust" elseif roll < 0.55 then return "sweep" elseif roll < 0.75 then return "storm" elseif roll < 0.9 then return "lunge" end
      return "rise"
    end },
}

-- ============================================================================ enemy object
local Enemy = {}
Enemy.__index = function(t, k) return Enemy[k] end

function M.setup(g) game = g end

function M.spawn(kind, x, from_side)
  local T = M.TYPES[kind]
  local sp = sprites.actor(T.key)
  local e = combat.actor({ key = T.key, x = x, facing = -from_side, hp = T.hp, posture = T.posture, scale = T.scale, team = "enemy", moveset = T.moves(sp.anims) })
  setmetatable(e, Enemy)
  e.kind, e.T = kind, T
  e.heavy, e.boss = T.heavy, T.boss
  e.cooldown = 0.6 + game.rng:float(0, 0.8)
  e.guard_t = 0
  e.phase2 = false
  e.ghost_t = 0
  -- leap in from the side
  e.y, e.vy, e.vx, e.on_ground = combat.GROUND - 10, -320, -from_side * 140, false
  e.state = "enter"
  return e
end

function Enemy:attacking()
  return self.runner.move ~= nil and self.runner.move.hits[1] ~= nil
end

function Enemy:speed_mult()
  return self.phase2 and 1.2 or 1
end

---Start an attack with a readable telegraph.
function Enemy:attack(name)
  local r = self.runner
  r:play(name)
  local d = r.move
  if d.rage then
    feel.popup("反!", self.x, self.y - self.hh * self.scale - 16, { size = 16, color = 0xff7040ff, life = 0.5 })
    feel.flash(self, 0.15, 0xff7040ff)
    game.sfx("swing_heavy", { pitch = 0.7, volume = 0.6 })
  elseif d.unblockable then
    feel.popup("危", self.x, self.y - self.hh * self.scale - 16, { size = 18, color = 0xff3040ff, life = 0.6 })
    vfx.strip("boss_windup", self.x, self.y - 20, { scale = 0.9 * self.scale, back = true, color = 0xff8080ff })
    game.sfx("torch", { pitch = 0.8, volume = 0.7 })
  else
    feel.popup("!", self.x, self.y - self.hh * self.scale - 14, { size = 14, color = 0xffcd75ff, life = 0.4 })
  end
  self.cooldown = game.rng:float(self.T.cooldown[1], self.T.cooldown[2]) / self:speed_mult()
end

function Enemy:update(dt)
  feel.flash_update(self, dt)
  self.block_flash = math.max(0, (self.block_flash or 0) - dt)
  if feel.thaw(self) then return end
  dt = dt * self:speed_mult()
  local p = game.player
  local r = self.runner
  self.anim_t = self.anim_t + dt
  self.recover_t = self.recover_t - dt
  if self.recover_t <= 0 and self.state ~= "broken" then self.posture = math.max(0, self.posture - 22 * dt) end
  self.rage = math.max(0, (self.rage or 0) - dt * 1.4)
  -- rage: shrug off a hit string with an armored counterattack
  if (self.rage or 0) >= self.T.rage and self.on_ground and (self.state == "hurt" or self.state == "free" or self.state == "down") and game.player.alive then
    self.rage = 0
    self.state, self.stun = "free", 0
    self.facing = game.player.x >= self.x and 1 or -1
    self:attack("burst")
  end

  if self.state == "dead" then
    self.dead_t = self.dead_t + dt
    self.spin = (self.spin or 0) + dt * 6 * (self.facing > 0 and -1 or 1)
    if self.dead_t > 1.4 then self.alive = false end
    combat.physics(self, dt)
    return
  elseif self.state == "enter" then
    combat.physics(self, dt)
    if self.on_ground then self.state = "free" end
    return
  end
  local was = self.state
  if self.state == "broken" then
    self.broken_t = self.broken_t - dt
    if self.broken_t <= 0 then
      self.state, self.posture = "free", 0
    end
  elseif self.state == "hurt" then
    self.stun = self.stun - dt
    if self.stun <= 0 then self.state = "free" end
  elseif self.state == "down" then
    self.stun = self.stun - dt
    if self.stun <= 0 then self.state = "free" end
  end
  -- hitstun does not stop the attack clock, and recovering next to the player means a quick
  -- wake-up strike: a mashing player meets it with an auto-deflect (弹刀 -> 折月)
  if not r.move then self.cooldown = self.cooldown - dt end
  if self.state == "free" and was ~= "free" and p.alive and math.abs(p.x - self.x) <= self.T.range * 1.2 then
    self.cooldown = math.min(self.cooldown, game.rng:float(0.05, 0.3))
  end

  -- boss phase 2
  if self.boss and not self.phase2 and self.hp < self.max_hp * 0.5 then
    self.phase2 = true
    feel.impact(3)
    feel.slowmo(0.2, 0.5, 0.5)
    feel.popup("怒", self.x, self.y - 80, { size = 28, color = 0xff3040ff, life = 1.2 })
    game.sfx("magic", { pitch = 0.5, volume = 1 })
    vfx.strip("shadow_burst", self.x, self.y - 30, { scale = 2 })
    game.hud.callout_small("梁震 · 怒")
    self.posture = 0
  end

  if self.state == "free" and not r.move then
    local dx = p.x - self.x
    local dist = math.abs(dx)
    if p.alive then self.facing = dx >= 0 and 1 or -1 end
    -- shield bearers raise their guard when the player swings nearby
    self.guarding = false
    if self.T.guard and dist < 90 then
      self.guard_t = self.guard_t - dt
      if p.runner.move and p.runner:phase() ~= "recovery" and not p.runner:has_tag("hurt") then self.guard_t = 0.5 end
      if self.guard_t > 0 then self.guarding = true end
    end
    if self.guarding then
      self.vx = 0
    elseif self.cooldown <= 0 and dist <= self.T.range and p.alive and game.token(self) then
      self:attack(self.T.pick(self, dist))
    elseif self.boss and self.cooldown <= 0 and dist > 120 and p.alive then
      self:attack(self.T.pick(self, dist))
    elseif self.T.mid and self.cooldown <= 0 and dist >= self.T.mid[1] and dist <= self.T.mid[2] and p.alive and p.on_ground and game.token(self) and game.rng:chance(0.04) then
      self:attack(self.T.mid[3])
    elseif dist > self.T.range * 0.85 then
      self.vx = self.facing * self.T.speed
    elseif dist < self.T.range * 0.45 then
      self.vx = -self.facing * self.T.speed * 0.5
    else
      self.vx = 0
    end
  end

  local had_move = r.move
  r:update(dt)
  -- after an attack: twins hop away sometimes
  if had_move and had_move.hits[1] and not r.move and self.kind == "twin" and self.state == "free" and game.rng:chance(0.3) then r:play("hop") end
  -- boss leap: dive lands in a quake
  if r.name == "rise" and r.frame == 3 and not self.rose then
    self.rose = true
    self.vy, self.on_ground = -560, false
    local p2 = game.player
    self.vx = (p2.x - self.x) / 0.9
  end
  if r.name == "dive" and self.on_ground then
    r:play("quake")
    vfx.strip("ground_smash", self.x, combat.GROUND, { scale = 2.2 })
    vfx.ring(self.x, combat.GROUND - 4, 110, 0xff8060ff, 0.35, 4)
    vfx.dust_puff(self.x, combat.GROUND, 20)
    game.cam:add_trauma(0.7)
    game.sfx("land", { pitch = 0.5, volume = 1 })
  end
  if r.name ~= "rise" then self.rose = false end
  if r.name == "dive" and r.frame >= 5 then self.vx = self.vx * 0.9 end

  combat.physics(self, dt)

  if self.phase2 then
    self.ghost_t = self.ghost_t - dt
    if self.ghost_t <= 0 and r.move then
      self.ghost_t = 0.05
      local anim, f = self:current_frame()
      sprites.ghost(anim, f, self.x, self.y, self.facing, self.scale, 0xff3040ff, 0.25)
    end
  end
end

function Enemy:on_hurt(att, h, dmg)
  local dir = att.facing
  if h.radial then dir = self.x >= att.x and 1 or -1 end
  -- the boss has poise: hits push and flash it but never interrupt its pattern
  -- (only a posture break, a deflect or a clash takes its turn away)
  if self.boss then
    self.rage = (self.rage or 0) + 1
    if self.on_ground then self.vx = dir * (h.knock or 60) * 0.12 end
    return
  end
  self.runner:stop()
  self.guarding = false
  self.anim, self.anim_t = "hit", 0
  self.rage = (self.rage or 0) + 1
  local resist = self.heavy and 0.55 or 1
  if self.boss then resist = 0.35 end
  if h.launch then
    self.vy, self.on_ground, self.state = -h.launch * (self.boss and 0.5 or 1), false, "air"
    self.vx = dir * (h.knock or 30) * resist
    self.juggle = 0
    self.hang_t = 0.12
  elseif not self.on_ground then
    self.juggle = self.juggle + 1
    local decay = math.max(0.45, 1 - self.juggle * 0.06)
    self.vy = -(h.air_lift or 140) * decay
    if h.spike then self.vy = h.spike end
    self.vx = dir * (h.knock or 40) * 0.6
    self.hang_t = h.spike and 0 or 0.22
    self.state = "air"
  else
    self.state, self.stun = "hurt", (h.stun or 0.3) * (self.boss and 0.5 or 1)
    self.vx = dir * (h.knock or 80) * resist
    if h.lift and not self.boss then
      self.vy, self.on_ground, self.state = -h.lift, false, "air"
    end
  end
end

function Enemy:on_land(impact)
  if self.state == "air" or self.state == "hurt" then
    if impact > 300 then
      -- ground bounce
      self.vy, self.on_ground = -impact * 0.32, false
      vfx.dust_puff(self.x, combat.GROUND, 8)
      game.sfx("land", { pitch = 0.8, volume = 0.6 })
      feel.hitstop(2, self)
      game.cam:add_trauma(0.15)
    else
      self.state, self.stun = "down", 0.45
      vfx.dust_puff(self.x, combat.GROUND, 5)
    end
  elseif self.state == "dead" then
    if impact > 200 then self.vy, self.on_ground = -impact * 0.25, false end
  end
  if self.runner.name ~= "dive" then self.vx = self.vx * 0.5 end
end

function Enemy:on_death(att, h)
  self.state, self.dead_t = "dead", 0
  self.runner:stop()
  self.vx = att.facing * (self.boss and 120 or 300)
  self.vy, self.on_ground = -260, false
  vfx.ink_burst(self.x, self.y - 22, att.facing, 40)
  vfx.strip("shadow_burst", self.x, self.y - 22, { scale = self.boss and 2 or 1 })
  for _ = 1, 3 do vfx.stain(self.x + math.random(-20, 20), combat.GROUND, 10) end
  game.on_enemy_dead(self, att, h)
end

function Enemy:current_frame()
  local r = self.runner
  local A = self.sprites.anims
  if r.move then return A[r.move.anim], r.frame end
  local st = self.state
  if st == "hurt" then return A.hit, math.min(4, sprites.frame_at(A.hit, self.anim_t * 1.4, false)) end
  if st == "air" or st == "dead" then return A.hit, 2 end
  if st == "down" then return A.hit, 5 + math.min(4, math.floor((0.45 - self.stun) / 0.45 * 5)) end
  if st == "broken" then return A.hit, 3 end
  if st == "enter" then return A.jump, self.vy < 0 and 6 or 11 end
  if self.guarding then return A.guard, sprites.frame_at(A.guard, self.anim_t) end
  if math.abs(self.vx) > 20 then
    local a = math.abs(self.vx) > 90 and A.run or A.walk
    return a, sprites.frame_at(a, self.anim_t)
  end
  return A.weapon_ready, sprites.frame_at(A.weapon_ready, self.anim_t)
end

function Enemy:draw()
  local anim, f = self:current_frame()
  local r = self.runner
  local amount, color = feel.flash_amount(self), self.flash_color
  -- telegraph glow while winding up
  if r.move and r:phase() == "startup" then
    local pulse = 0.35 + 0.25 * math.sin(moon.sys.time() * 30)
    if pulse > amount then
      amount = pulse
      color = r.move.unblockable and RED or ORANGE
    end
  end
  if self.state == "broken" and amount < 0.2 then
    amount, color = 0.25 + 0.15 * math.sin(moon.sys.time() * 12), 0xffcd75ff
  end
  if (self.block_flash or 0) > 0 then amount, color = 0.6, 0x9fd0ffff end
  local alpha = 1
  if self.state == "dead" then alpha = math.max(0, 1 - math.max(0, self.dead_t - 0.6) / 0.8) end
  moon.gfx.set_color(moon.gfx.rgba(1, 1, 1, alpha))
  local rot = self.state == "dead" and (self.spin or 0) or 0
  feel.draw_flashed(self, function()
    sprites.draw(anim, f, math.floor(self.x + 0.5), math.floor(self.y + 0.5), self.facing, self.scale, rot)
  end, amount, color)
  moon.gfx.set_color("white")
  -- dizzy stars when broken
  if self.state == "broken" then
    local t = moon.sys.time() * 5
    for i = 0, 2 do
      local a = t + i * 2.1
      moon.gfx.set_color(0xffcd75ff)
      moon.gfx.circle("fill", self.x + math.cos(a) * 10, self.y - self.hh * self.scale - 6 + math.sin(a) * 3, 1.5)
    end
    moon.gfx.set_color("white")
  end
end

return M
