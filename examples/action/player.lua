-- 沈照 — the player. Moves come straight from the animation data (cue frames = hit frames); a move
-- graph decides what an attack press does in the current situation, so mashing one button flows
-- through ground strings, launchers, air chases, plunges, counters and executions on its own.
local action, feel = moon.action, moon.feel
local combat = require("combat")
local sprites = require("sprites")
local vfx = require("vfx")

local M = {}
local game

-- The six contextual moves (shown in the move list, called out when they trigger).
M.AUTO = {
  { id = "dash", name = "追风", how = "闪避中/后攻击，或敌人在中距离时攻击：突进连斩" },
  { id = "launcher", name = "挑天", how = "地面连击第四击 / ↑+攻击 / 命中后重击：挑空" },
  { id = "chase", name = "追天", how = "敌人被挑空后攻击：自动跃起追击，接空中连斩" },
  { id = "plunge", name = "坠星", how = "空中连斩末段 / ↓+攻击 / 空中重击：俯冲震地" },
  { id = "counter", name = "折月", how = "弹刀或完美闪避后攻击：瞬身反击" },
  { id = "execute", name = "惊鸿", how = "敌人破势时攻击，或气满时攻击：处决" },
}
M.AUTO_NAME = {}
for _, a in ipairs(M.AUTO) do M.AUTO_NAME[a.id] = a.name end

-- ============================================================================ moves
local function moves(anims)
  return action.moveset({
    -- ground string: 快手 → 兵器主动作 → 快手 → 挑天
    jab = { anim = "quick", speed = 1.8, tags = { "ground", "light" }, fx = "palm", swing = "swing_light",
      hits = { { frame = 4, frames = 2, box = { 2, -40, 42, 30 }, damage = 7, posture = 7, knock = 70, stun = 0.34, hitstop = 4, kind = "palm", shake = 0.1, kick = 2, qi = 4 } },
      cancel = { hit = 5, whiff = 6 }, motion = { { 0, 4, 95 } } },
    cut = { anim = "weapon_main", speed = 1.75, tags = { "ground", "light", "blade" }, fx = "cut", swing = "swing_light",
      hits = { { frame = 6, frames = 3, box = { -2, -48, 66, 44 }, damage = 10, posture = 9, knock = 90, stun = 0.36, hitstop = 5, kind = "blade", shake = 0.14, kick = 3, qi = 5 } },
      cancel = { hit = 8, whiff = 10 }, motion = { { 0, 6, 80 } } },
    jab2 = { anim = "quick", speed = 2.0, tags = { "ground", "light" }, fx = "palm", swing = "swing_light",
      hits = { { frame = 4, frames = 2, box = { 2, -40, 44, 30 }, damage = 8, posture = 8, knock = 60, stun = 0.36, hitstop = 4, kind = "palm", shake = 0.12, kick = 2, qi = 4 } },
      cancel = { hit = 5, whiff = 6 }, motion = { { 0, 4, 90 } } },
    launcher = { anim = "heavy", speed = 1.7, tags = { "ground", "heavy" }, fx = "launch", swing = "swing_heavy", auto = "launcher",
      hits = { { frame = 7, frames = 2, box = { -2, -54, 50, 52 }, damage = 13, posture = 16, launch = 360, knock = 30, stun = 0.8, hitstop = 7, kind = "palm",
        shake = 0.3, zoom = 0.03, kick = 2, kick_y = -4, breaker = true, qi = 8, big = true, pitch = 0.85 } },
      cancel = { hit = 9, whiff = 11 }, motion = { { 0, 7, 70 } } },
    crash = { anim = "heavy", speed = 1.45, tags = { "ground", "heavy" }, fx = "crash", swing = "swing_heavy",
      hits = { { frame = 8, frames = 2, box = { 4, -48, 58, 44 }, damage = 16, posture = 26, knock = 330, lift = 110, stun = 0.6, hitstop = 8, kind = "palm",
        shake = 0.35, zoom = 0.04, kick = 5, chroma = 0.6, breaker = true, qi = 8, big = true, pitch = 0.75 } },
      cancel = { hit = 9, whiff = 11 }, motion = { { 2, 8, 85 } } },
    -- 追风: dash through with two strikes
    dash = { anim = "signature", speed = 1.55, tags = { "dash" }, invuln = { 0, 8 }, ghost = true, passthrough = true, fx = "dash", swing = "dash", auto = "dash",
      hits = {
        { frame = 6, frames = 2, box = { -14, -44, 56, 44 }, damage = 9, posture = 10, knock = 150, lift = 60, stun = 0.4, hitstop = 4, kind = "palm", qi = 5 },
        { frame = 13, frames = 2, box = { -14, -46, 62, 46 }, damage = 13, posture = 16, knock = 240, lift = 170, stun = 0.6, hitstop = 6, kind = "palm", shake = 0.25,
          breaker = true, qi = 6, big = true } },
      cancel = { hit = 14, whiff = 16 }, motion = { { 1, 8, 330 }, { 9, 14, 170 }, { 15, 17, 20 } } },
    -- 追天: leap to the airborne enemy, then the air string
    chase = { anim = "jump", first_frame = 4, last_frame = 8, speed = 1.8, tags = { "air" }, ghost = true, next = "air_cut", auto = "chase", swing = "jump" },
    air_cut = { anim = "weapon_main", speed = 2.0, tags = { "air", "blade" }, fx = "aircut", swing = "swing_light", hang = true,
      hits = { { frame = 6, frames = 3, box = { -10, -54, 64, 58 }, damage = 9, posture = 8, air_lift = 170, knock = 40, stun = 0.5, hitstop = 4, kind = "blade", qi = 5 } },
      cancel = { hit = 8, whiff = 10 } },
    air_jab = { anim = "quick", speed = 2.1, tags = { "air" }, fx = "palm", swing = "swing_light", hang = true,
      hits = { { frame = 4, frames = 2, box = { 0, -48, 44, 46 }, damage = 8, posture = 7, air_lift = 160, knock = 30, stun = 0.5, hitstop = 4, kind = "palm", qi = 4 } },
      cancel = { hit = 5, whiff = 6 } },
    air_cut2 = { anim = "weapon_main", speed = 2.1, tags = { "air", "blade" }, fx = "aircut", swing = "swing_light", hang = true,
      hits = { { frame = 6, frames = 3, box = { -10, -54, 66, 58 }, damage = 10, posture = 9, air_lift = 190, knock = 50, stun = 0.5, hitstop = 5, kind = "blade", qi = 5 } },
      cancel = { hit = 8, whiff = 10 } },
    -- 坠星: dive, then a shockwave on landing
    plunge = { anim = "weapon_signature", first_frame = 0, last_frame = 8, speed = 1.8, hold = true, tags = { "air", "plunge" }, ghost = true, fx = "plunge", swing = "swing_heavy", auto = "plunge",
      hits = { { frame = 6, frames = 3, box = { -12, -40, 56, 56 }, damage = 8, posture = 8, spike = 420, stun = 0.6, hitstop = 3, kind = "blade", qi = 3 } },
      motion = function(_, r)
        if r.frame >= 5 then return 0, 640 end
        return 0, -30
      end },
    plunge_land = { anim = "weapon_signature", first_frame = 9, last_frame = 19, speed = 1.6, tags = { "ground", "plunge" }, invuln = { 9, 11 }, fx = "smash",
      hits = { { frame = 9, frames = 2, box = { -76, -44, 152, 48 }, damage = 22, posture = 30, launch = 240, knock = 190, radial = true, stun = 0.8, hitstop = 9,
        kind = "palm", shake = 0.55, zoom = 0.05, chroma = 0.8, breaker = true, qi = 10, big = true, pitch = 0.6 } },
      cancel = { hit = 12, whiff = 14 } },
    -- 折月: counter after a deflect / perfect dodge
    counter = { anim = "fusion", speed = 1.5, tags = { "counter" }, invuln = { 0, 15 }, ghost = true, fx = "counter", swing = "swing_heavy", auto = "counter",
      hits = {
        { frame = 7, frames = 2, box = { -6, -48, 56, 48 }, damage = 18, posture = 40, knock = 60, stun = 0.9, hitstop = 9, kind = "palm", shake = 0.3, zoom = 0.05,
          breaker = true, qi = 10, big = true },
        { frame = 13, frames = 2, box = { -6, -48, 64, 48 }, damage = 24, posture = 50, knock = 290, lift = 210, stun = 1.0, hitstop = 11, kind = "palm", shake = 0.45,
          zoom = 0.06, chroma = 1, breaker = true, qi = 12, big = true, pitch = 0.8 } },
      cancel = { hit = 14, whiff = 16 }, motion = { { 0, 6, 60 }, { 7, 12, 40 } } },
    -- 惊鸿: execution
    execute = { anim = "weapon_signature", speed = 1.25, tags = { "execute" }, invuln = { 0, 19 }, ghost = true, fx = "execute", swing = "swing_heavy", auto = "execute",
      hits = {
        { frame = 7, frames = 2, box = { -12, -68, 76, 72 }, damage = 40, posture = 100, launch = 280, stun = 1.4, hitstop = 12, kind = "blade", shake = 0.5, zoom = 0.08,
          chroma = 1.2, breaker = true, crit = true, big = true, pitch = 0.7 },
        { frame = 14, frames = 2, box = { -12, -54, 104, 58 }, damage = 70, posture = 100, knock = 470, lift = 130, stun = 1.4, hitstop = 16, kind = "blade", shake = 0.8,
          zoom = 0.12, chroma = 2, breaker = true, crit = true, big = true, impact = 3, pitch = 0.55 } },
      cancel = { hit = 17 }, motion = { { 0, 6, 40 }, { 12, 14, 130 } } },
    deflect = { anim = "deflect", speed = 1.7, tags = { "deflect" }, invuln = { 0, 13 }, cancel = { any = 4 }, motion = { { 0, 3, -60 } } },
    dodge = { anim = "dodge", speed = 1.5, tags = { "dodge" }, invuln = { 0, 7 }, cancel = { any = 8 }, ghost = true, motion = { { 0, 7, 340 }, { 8, 11, 60 } } },
    hurt = { anim = "hit", speed = 1.4, tags = { "hurt" }, cancel = { any = 6 } },
  }, anims)
end

-- ============================================================================ helpers
local function nearest(p, maxd, front_only, pred)
  local best, bd = nil, maxd
  for _, e in ipairs(game.enemies) do
    if e.alive and e.state ~= "dead" and (not pred or pred(e)) then
      local dx = e.x - p.x
      local d = math.abs(dx)
      if d < bd and (not front_only or dx * p.facing >= -6) and math.abs(e.y - p.y) < 90 then best, bd = e, d end
    end
  end
  return best, bd
end
M.nearest = nearest

local function airborne_target(p)
  return nearest(p, 220, false, function(e) return not e.on_ground and e.state ~= "free" end)
end

local function executable(p)
  local e = nearest(p, 150, false, function(x) return x.state == "broken" end)
  if e then return e end
  if p.qi >= 100 then return nearest(p, 90, false) end
end

-- ============================================================================ graph
local function graph()
  local A = action
  return A.graph({
    -- defense first
    { input = "dodge", from = "*", anytime = true, priority = 100, to = "dodge",
      when = function(p, r) return (not r:has_tag("hurt") or r.frame >= 3) and not r:has_tag("execute") and (p.on_ground or not p.air_dodged) end },
    -- 惊鸿: execution on a broken enemy or with full qi
    { input = "attack", from = "*", priority = 95, to = "execute", when = function(p, r) return not r:has_tag("execute") and executable(p) ~= nil end },
    { input = "heavy", from = "*", priority = 95, to = "execute", when = function(p, r) return not r:has_tag("execute") and executable(p) ~= nil end },
    -- 折月: counter window after deflect / perfect dodge (can cancel anything but hurt)
    { input = "attack", from = "*", anytime = true, priority = 90, to = "counter", when = function(p, r) return p.counter_t > 0 and not r:has_tag("hurt") and not r:has_tag("counter") end },
    { input = "heavy", from = "*", anytime = true, priority = 90, to = "counter", when = function(p, r) return p.counter_t > 0 and not r:has_tag("hurt") and not r:has_tag("counter") end },
    -- air
    { input = "heavy", from = { "free", "tag:air" }, priority = 80, to = "plunge", when = function(p) return not p.on_ground and p.y < combat.GROUND - 24 end },
    { input = "attack", from = { "free", "tag:air" }, priority = 79, to = "plunge",
      when = function(p) return not p.on_ground and p.y < combat.GROUND - 24 and (p.down or p.air_chain >= 3) end },
    { input = "attack", from = { "free", "air_jab", "air_cut2" }, priority = 70, to = "air_cut", when = function(p, r) return not p.on_ground and (r.name ~= "air_cut2" or p.air_chain < 3) end },
    { input = "attack", from = "air_cut", priority = 70, to = "air_jab", when = function(p) return not p.on_ground end },
    { input = "attack", from = "air_jab", priority = 71, to = "air_cut2", when = function(p) return not p.on_ground and p.air_chain < 3 end },
    -- 追天: jump after the enemy we launched
    { input = "attack", from = { "free", "tag:ground" }, priority = 65, to = "chase", when = function(p) return p.on_ground and p.chase_t > 0 and airborne_target(p) ~= nil end },
    -- 挑天: up + attack, or heavy after a ground hit
    { input = "attack", from = { "free", "tag:light" }, priority = 62, to = "launcher", when = function(p) return p.on_ground and p.up end },
    { input = "heavy", from = "tag:light", priority = 61, to = "launcher", when = function(p, r) return p.on_ground and r.connected end },
    -- 追风: after a dodge, or to close distance
    { input = "attack", from = { "free", "dodge" }, anytime = true, priority = 60, to = "dash",
      when = function(p, r) return p.on_ground and (r.name == "dodge" or p.since_dodge < 0.3) end },
    { input = "attack", from = { "free", "tag:ground" }, priority = 55, to = "dash",
      when = function(p, r)
        if not p.on_ground or r.name == "dash" then return false end
        local e, d = nearest(p, 260, false)
        return e ~= nil and d > 72 and nearest(p, 60, false) == nil
      end },
    -- ground string (the 4th hit auto-launches)
    { input = "attack", from = "free", priority = 10, to = "jab", when = function(p) return p.on_ground end },
    { input = "attack", from = "jab", priority = 10, to = "cut" },
    { input = "attack", from = "cut", priority = 10, to = "jab2" },
    { input = "attack", from = "jab2", priority = 10, to = "launcher" },
    { input = "attack", from = { "launcher", "crash", "dash", "plunge_land", "counter", "execute" }, priority = 9, to = "jab", when = function(p) return p.on_ground end },
    { input = "heavy", from = { "free", "tag:ground" }, priority = 8, to = "crash", when = function(p, r) return p.on_ground and r.name ~= "crash" end },
  })
end

-- ============================================================================ player object
function M.new(g, x)
  game = g
  local sp = sprites.actor("player")
  local p = combat.actor({ key = "player", x = x, facing = 1, hp = 240, posture = 999, team = "player", moveset = moves(sp.anims) })
  p.max_hp = 240
  p.qi = 0
  p.counter_t, p.counter_target = 0, nil
  p.chase_t, p.since_dodge = 0, 9
  p.air_chain, p.air_dodged, p.jumps = 0, false, 0
  p.last_press, p.tick = -100, 0
  p.buffer = action.buffer({ attack = 14, heavy = 14, dodge = 8, jump = 8 }, 10)
  p.graph = graph()
  p.ghost_t = 0
  p.triggered = {}
  p.runner.on_event = nil
  setmetatable(p, { __index = M })
  return p
end

---Called whenever a move starts: facing, magnetism, sounds, callouts, special setups.
function M:start_move(name)
  local d = self.runner.move
  local e, dist = nearest(self, 110, false)
  -- auto-face the closest enemy (mash-friendly), unless steering
  if e and self.input_x == 0 and name ~= "dodge" then self.facing = e.x >= self.x and 1 or -1 end
  if name == "dodge" and self.input_x ~= 0 then self.facing = self.input_x end
  -- lunge magnetism: stop next to the target instead of overshooting / falling short
  self.motion_scale = 1
  if e and dist and d.tags and (d.tagset.ground or d.tagset.light) and name ~= "dash" then
    self.motion_scale = math.max(0.25, math.min(1.5, (dist - 26) / 40))
  end
  if d.swing == "swing_light" then game.sfx("swing_light", { pitch = 0.95 + math.random() * 0.2, volume = 0.6 })
  elseif d.swing == "swing_heavy" then game.sfx("swing_heavy", { pitch = 0.9 + math.random() * 0.15, volume = 0.75 })
  elseif d.swing == "dash" then game.sfx("dash", { pitch = 1.1, volume = 0.8 }) end
  if d.auto then
    self.triggered[d.auto] = (self.triggered[d.auto] or 0) + 1
    game.hud.callout(M.AUTO_NAME[d.auto], d.auto)
  end
  if d.tagset.air then
    self.air_chain = self.air_chain + (name ~= "chase" and name ~= "plunge" and 1 or 0)
  end
  if name == "chase" then
    local t = airborne_target(self)
    if t then
      self.facing = t.x >= self.x and 1 or -1
      local rise = math.max(30, math.min(130, (self.y - t.y) + 10))
      self.vy = -math.sqrt(2 * combat.GRAVITY * rise)
      local t_air = -self.vy / combat.GRAVITY
      self.vx = (t.x - self.facing * 22 - self.x) / t_air
      t.hang_t = math.max(t.hang_t, 0.45)
    else
      self.vx, self.vy = 0, -340
    end
    self.on_ground = false
    self.air_chain = 0
    game.sfx("jump", { volume = 0.7 })
    vfx.dust_puff(self.x, combat.GROUND, 8)
  elseif name == "counter" then
    -- blink beside the attacker
    local t = self.counter_target
    if t and t.alive then
      local side = (self.x <= t.x) and -1 or 1
      self.x = t.x + side * 26
      self.facing = -side
    end
    self.counter_t = 0
    feel.slowmo(0.4, 0.2, 0.3)
    game.sfx("magic", { pitch = 1.4, volume = 0.6 })
    vfx.ring(self.x, self.y - 22, 30, 0x73eff7ff, 0.3, 2)
  elseif name == "execute" then
    local t = executable(self)
    if t then
      self.exec_target = t
      local side = (self.x <= t.x) and -1 or 1
      self.x = t.x + side * 30
      self.facing = -side
      if t.state ~= "broken" then combat.break_posture(t, self.facing) end
    end
    if self.qi >= 100 then self.qi = 0 end
    self.ghosting = true
    feel.slowmo(0.35, 0.35, 0.3)
    feel.zoom(0.1)
    game.sfx("magic", { pitch = 0.8, volume = 0.9 })
    vfx.strip("shadow_burst", self.x, self.y - 24, { scale = 1.4, back = true })
  elseif name == "plunge" then
    self.vy = -120
  elseif name == "dodge" then
    if not self.on_ground then self.air_dodged = true end
    self.since_dodge = 0
    self.dodge_tick = self.tick
    game.sfx("dash", { volume = 0.7 })
    vfx.dust_puff(self.x, combat.GROUND, 6)
  elseif name == "dash" then
    self.ghosting = true
    local t, td = nearest(self, 260, false)
    if t then
      self.facing = t.x >= self.x and 1 or -1
      -- the dash covers ~150 px at scale 1: stretch or shrink it to arrive next to the target
      self.motion_scale = math.max(0.5, math.min(1.9, (td - 20) / 150))
    end
  end
  -- fx tied to the move's hit frames are spawned in M:fx_for_hit
end

---Visuals that go with a hit frame starting (whether or not it connects).
function M:hit_frame_fx(h)
  local d = self.runner.move
  local f = self.facing
  local x, y = self.x, self.y
  if d.fx == "cut" or d.fx == "aircut" then
    vfx.arc(x + f * 6, y - 26, f, 44, 9, -1.25, 0.85, 0xe8fbffff, 0.16)
    vfx.strip("sword_sweep", x + f * 30, y - 26, { facing = f, scale = 0.9, rot = (d.fx == "aircut") and -0.3 * f or 0 })
  elseif d.fx == "palm" then
    vfx.strip("air_cut", x + f * 26, y - 28, { facing = f, scale = 0.55 })
    vfx.ring(x + f * 30, y - 28, 14, 0xb8f4ffff, 0.15, 2)
  elseif d.fx == "launch" then
    vfx.arc(x + f * 10, y - 20, f, 40, 8, 0.6, -1.4, 0xb8f4ffff, 0.2)
    vfx.strip("air_cut", x + f * 22, y - 36, { facing = f, scale = 0.8, rot = -1.2 * f })
  elseif d.fx == "crash" then
    vfx.strip("air_cut", x + f * 34, y - 26, { facing = f, scale = 1.0 })
    vfx.ring(x + f * 36, y - 26, 30, 0xb8f4ffff, 0.25, 3)
    vfx.qi:emit(14, x + f * 30, y - 26)
  elseif d.fx == "dash" then
    vfx.arc(x - f * 4, y - 24, f, 40, 10, -0.9, 0.9, 0xb8f4ffff, 0.16)
    vfx.strip("air_cut", x + f * 20, y - 26, { facing = f, scale = 0.8 })
  elseif d.fx == "plunge" then
    vfx.arc(x, y - 30, f, 36, 8, -1.6, 0.4, 0xe8fbffff, 0.18)
  elseif d.fx == "smash" then
    vfx.strip("ground_smash", x, combat.GROUND, { scale = 1.6 })
    vfx.ring(x, combat.GROUND - 4, 80, 0xb8f4ffff, 0.3, 3)
    vfx.dust_puff(x - 20, combat.GROUND, 10)
    vfx.dust_puff(x + 20, combat.GROUND, 10)
    vfx.leaves:emit(20, x + math.random(-120, 120), combat.GROUND - 150)
    game.sfx("land", { pitch = 0.6, volume = 1 })
  elseif d.fx == "counter" then
    vfx.strip("greatsword_arc", x + f * 20, y - 26, { facing = f, scale = 1.0 })
    vfx.ring(x + f * 28, y - 26, 34, 0x73eff7ff, 0.25, 3)
  elseif d.fx == "execute" then
    if h.index == 1 then
      vfx.arc(x + f * 4, y - 34, f, 62, 14, -2.2, 0.6, 0xffffffff, 0.22)
      vfx.strip("greatsword_arc", x + f * 26, y - 36, { facing = f, scale = 1.3, rot = -0.5 * f })
    else
      vfx.arc(x + f * 10, y - 26, f, 90, 10, -0.35, 0.35, 0xfff2c0ff, 0.25)
      vfx.strip("dagger_thrust", x + f * 52, y - 26, { facing = f, scale = 1.4 })
    end
  end
end

-- ============================================================================ input + update
---Feed this tick's presses into the buffer.
function M:read_input(input)
  self.input_x = (input.down("right") and 1 or 0) - (input.down("left") and 1 or 0)
  self.up = input.down("up")
  self.down = input.down("down")
  for _, name in ipairs({ "attack", "heavy", "dodge", "jump" }) do
    if input.pressed(name) then
      input.consume(name)
      self.buffer:press(name)
      if name == "attack" or name == "heavy" then self.last_press = self.tick end
    end
  end
end

function M:update(dt)
  self.tick = self.tick + 1
  feel.flash_update(self, dt)
  local frozen = feel.thaw(self)
  self.buffer.paused = frozen
  if frozen then return end
  self.buffer:update()
  self.counter_t = math.max(0, self.counter_t - dt)
  self.chase_t = math.max(0, self.chase_t - dt)
  self.since_dodge = self.since_dodge + dt
  local r = self.runner

  -- jump (not a move: it cancels light moves and dodges)
  if self.buffer:has("jump") and (r.move == nil or r:cancelable() or r:has_tag("dodge")) and not r:has_tag("hurt") then
    if self.on_ground or self.jumps < 2 then
      self.buffer:take("jump")
      r:stop()
      self.jumps = self.jumps + 1
      self.vy = self.on_ground and -360 or -300
      self.on_ground = false
      game.sfx("jump", { volume = 0.6, pitch = self.jumps == 2 and 1.2 or 1 })
      vfx.dust_puff(self.x, combat.GROUND, self.jumps == 2 and 0 or 6)
      if self.jumps == 2 then vfx.ring(self.x, self.y, 16, 0xb8f4ffff, 0.2, 2) end
    end
  end

  -- move graph
  local before = r.name
  local started = self.graph:step(r, self.buffer, self)
  if started then
    self.ghosting = false
    self:start_move(started)
  end

  -- free movement
  if not r.move then
    self.ghosting = false
    if self.on_ground then
      self.vx = self.input_x * 125
      if self.input_x ~= 0 then self.facing = self.input_x end
    else
      local target = self.input_x * 115
      self.vx = self.vx + (target - self.vx) * math.min(1, 10 * dt)
      if self.input_x ~= 0 then self.facing = self.input_x end
    end
  end

  -- hang while attacking in the air
  if r.move and r.move.hang and r:phase() ~= "recovery" then self.hang_t = math.max(self.hang_t, 0.06) end

  local frame_before = r.frame
  r:update(dt)
  -- hit-frame visuals when a hit frame begins
  if r.move then
    for _, h in ipairs(r.move.hits) do
      if r.frame == h.frame and (frame_before ~= h.frame or before ~= r.name) then
        self:hit_frame_fx(h)
      end
    end
  end
  combat.physics(self, dt)

  -- landing out of a plunge -> shockwave move
  if r.name == "plunge" and self.on_ground then
    r:play("plunge_land", { keep_chain = true })
    self:hit_frame_fx(r.move.hits[1])
  end

  -- animation state when not in a move
  self.anim_t = self.anim_t + dt
  if not r.move then
    local new
    if not self.on_ground then new = "jump" elseif math.abs(self.vx) > 10 then new = "run" else new = "idle" end
    if new ~= self.anim then self.anim, self.anim_t = new, 0 end
    if self.anim == "run" then
      local a = self.sprites.anims.run
      local f = sprites.frame_at(a, self.anim_t)
      if f ~= self.last_step and (f == 0 or f == 5) then game.sfx("foot_stone", { volume = 0.25, pitch = 0.9 + math.random() * 0.2 }) end
      self.last_step = f
    end
  end

  -- afterimages
  self.ghost_t = self.ghost_t - dt
  if (self.ghosting or (r.move and r.move.ghost) or game.witch_t > 0) and self.ghost_t <= 0 then
    self.ghost_t = 0.035
    local anim, f = self:current_frame()
    sprites.ghost(anim, f, self.x, self.y, self.facing, 1, game.witch_t > 0 and 0xb06cffff or 0x73eff7ff, 0.22)
  end
  if self.qi >= 100 and math.random() < 0.3 then vfx.qi:emit(1, self.x + math.random(-8, 8), self.y - math.random(0, 40)) end
end

function M:on_land(impact)
  self.air_chain, self.air_dodged, self.jumps = 0, false, 0
  if impact > 200 then
    vfx.dust_puff(self.x, combat.GROUND, 6)
    game.sfx("land", { volume = 0.5 })
  end
  if self.runner:has_tag("air") and self.runner.name ~= "plunge" then self.runner:stop() end
end

function M:on_hit(h, vic, dmg)
  self.qi = math.min(100, self.qi + (h.qi or 3))
  game.hud.combo_hit(self.runner.name, dmg)
  -- launched enemies open the air-chase window
  if h.launch then
    self.chase_t = 0.8
  end
  local d = self.runner.move
  if d.tagset.air then self.hang_t = 0.16 end
  if h.impact then feel.impact(h.impact) end
  if h.crit and h.index == 2 and d.tagset.execute then
    feel.slowmo(0.15, 0.5, 0.5)
  end
end

function M:on_clash(e)
  self.counter_t, self.counter_target = 1.0, e
  game.hud.style_bonus(80, "弹刀")
end

---Enemy hits arrive here first: perfect dodge, deflect (弹刀), or nil to take the hit.
function M:incoming(att, h, cx, cy)
  local r = self.runner
  if r:invulnerable() then
    if r.name == "dodge" and self.tick - (self.dodge_tick or -100) <= 10 and not self.perfect_tick_used then
      self.perfect_tick_used = self.dodge_tick
      game.witch_t = 1.4
      feel.slowmo(0.5, 0.1, 0.2)
      self.counter_t, self.counter_target = 1.3, att
      feel.popup("残影!", self.x, self.y - 58, { size = 16, color = 0xb06cffff, life = 0.9 })
      game.sfx("dash", { pitch = 0.6, volume = 1 })
      game.chroma(1)
      game.hud.style_bonus(100, "完美闪避")
      game.hud.callout_small("完美闪避  WITCH TIME")
    end
    return "miss"
  end
  if h.unblockable then return nil end
  -- mash-friendly deflect: any attack press in the last 12 ticks parries a blockable hit
  if r:has_tag("hurt") or self.tick - self.last_press > 12 then return nil end
  self.facing = att.x >= self.x and 1 or -1
  r:play("deflect")
  self.vx = -self.facing * 50
  att.runner:stop()
  att.vx = -att.facing * (att.heavy and 50 or 150)
  att.state, att.stun, att.anim, att.anim_t = "hurt", att.heavy and 0.4 or 0.6, "hit", 0
  local broke = combat.posture_hit(att, h.parry_posture or 28)
  feel.hitstop(8, self, att)
  feel.slowmo(0.45, 0.08, 0.15)
  feel.zoom(0.05)
  game.chroma(0.9)
  game.cam:add_trauma(0.3)
  vfx.strip("perfect_parry", cx, cy, { scale = 1.1 })
  vfx.spark_burst(cx, cy, -att.facing, 20, 1.6)
  vfx.ring(cx, cy, 30, 0xffe9a0ff, 0.2, 3)
  game.sfx("block", { pitch = 1.3 + math.random() * 0.1, volume = 1 })
  feel.popup("弹刀!", cx, cy - 16, { size = 18, color = 0xffe9a0ff, life = 0.8 })
  self.counter_t, self.counter_target = 1.0, att
  self.qi = math.min(100, self.qi + 6)
  game.hud.style_bonus(70, "弹刀")
  if broke then combat.break_posture(att, self.facing) end
  return "deflected"
end

function M:on_hurt(att, h, dmg)
  self.runner:play("hurt")
  self.vx = att.facing * (h.knock or 120) * 0.8
  if h.launch then
    self.vy, self.on_ground = -h.launch * 0.6, false
  end
  self.counter_t, self.ghosting = 0, false
  game.witch_t = 0
  game.sfx("hurt", { volume = 0.9 })
  game.cam:add_trauma(0.45)
  game.chroma(1.2)
  game.hud.combo_drop()
end

function M:on_death()
  self.alive = false
  self.state = "dead"
  feel.slowmo(0.25, 1, 0.5)
  game.on_player_dead()
end

---Animation and frame to draw now.
function M:current_frame()
  local r = self.runner
  local anims = self.sprites.anims
  if r.move then
    return anims[r.move.anim], r.frame
  end
  local a = anims[self.anim] or anims.idle
  if self.anim == "jump" then
    local f
    if self.vy < -200 then f = 5 elseif self.vy < -40 then f = 7 elseif self.vy < 80 then f = 9 elseif self.vy < 250 then f = 11 else f = 12 end
    return a, f
  end
  return a, sprites.frame_at(a, self.anim_t, true)
end

function M:draw()
  local anim, f = self:current_frame()
  feel.draw_flashed(self, function()
    sprites.draw(anim, f, math.floor(self.x + 0.5), math.floor(self.y + 0.5), self.facing)
  end)
end

return M
