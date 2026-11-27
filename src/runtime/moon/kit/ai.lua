-- moon.kit.ai — enemy behaviors as small state machines on plain data (e.ai), so they save,
-- snapshot and roll back with the entity. Call ai.update(e, dt) from the prefab's update.
--
--   entities/goblin.lua:
--     return { tags = { "enemy" }, body = { w = 12, h = 14 }, vel = true, speed = 40,
--              ai = { kind = "melee", sight = 120, reach = 18, windup = 0.35, recover = 0.6 },
--              update = function(e, dt) moon.kit.ai.update(e, dt) end,
--              on_ai_attack = function(e, target) target:damage(2, e) end }
--
-- Kinds (fields in e.ai; defaults in brackets):
--   "wander"  roams around its spawn point                          [range 48]
--   "patrol"  walks back and forth (turns at walls and range)       [range 64]
--   "melee"   patrol/wander, chase what it sees, windup -> attack -> recover   [sight 100, reach 16]
--   "ranged"  keeps between min and max distance, shoots with a cooldown        [min 40, max 110, cooldown 1.2]
--   "flee"    runs from the target while hp is below flee_at (fraction) [flee_at 0.3], then melee
-- Movement: side view sets e.vel.x (gravity does the rest); top-down (ai.topdown = true) sets both
-- axes. Speed = e.speed (40). Target: the nearest entity with tag ai.target ("player").
-- Events on the entity: on_ai_attack(target) when an attack lands (after windup),
-- on_ai_shoot(target), on_ai_state(new, old). At most ai.tokens attackers per target at once
-- (world.ai_tokens = 2 by default, ai.tokens per attacker) so crowds take turns.

local M = {}

local function dist2(a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  return dx * dx + dy * dy
end

local function set_state(e, s)
  local ai = e.ai
  if ai.state == s then return end
  local old = ai.state
  ai.state, ai.t = s, 0
  e:emit("ai_state", s, old)
end

local function find_target(e)
  local ai = e.ai
  local w = e.world
  if not w then return nil end
  local t = ai.target_id and w:get(ai.target_id)
  if t and not t._dead then return t end
  local list = w:tagged(ai.target or "player")
  local best, bd
  for _, c in ipairs(list) do
    local d = dist2(e, c)
    if not bd or d < bd then best, bd = c, d end
  end
  if best then ai.target_id = best.id end
  return best
end

local function move_toward(e, tx, ty, speed, away)
  local ai = e.ai
  local dx, dy = tx - e.x, ty - e.y
  if away then dx, dy = -dx, -dy end
  if ai.topdown then
    local len = math.sqrt(dx * dx + dy * dy)
    if len > 0.5 then
      if e.vel then
        e.vel.x, e.vel.y = dx / len * speed, dy / len * speed
      else
        e:move(dx / len * speed * ai.dt, dy / len * speed * ai.dt)
      end
    end
  else
    local dir = dx > 1 and 1 or (dx < -1 and -1 or 0)
    if e.vel then e.vel.x = dir * speed else e:move(dir * speed * ai.dt, 0) end
  end
  if dx ~= 0 then e.flip = dx < 0 end
end

local function stop(e)
  if e.vel then
    e.vel.x = 0
    if e.ai.topdown then e.vel.y = 0 end
  end
end

-- attack tokens: a few attackers per target at a time (kept on the target, so it is saved with it)
local function token(e, target, take)
  local w = e.world
  target.attackers = target.attackers or {}
  local holders = target.attackers
  for i, id in ipairs(holders) do
    if id == e.id then
      if take == false then table.remove(holders, i) end
      return true
    end
    local h = w:get(id)
    if not h or h._dead then
      table.remove(holders, i)
      return token(e, target, take)
    end
  end
  if take == false then return true end
  if #holders < (e.ai.tokens or w.ai_tokens or 2) then
    holders[#holders + 1] = e.id
    return true
  end
  return false
end

local function idle_move(e, ai, speed)
  ai.home_x, ai.home_y = ai.home_x or e.x, ai.home_y or e.y
  if ai.idle == "patrol" or ai.kind == "patrol" then
    local range = ai.range or 64
    ai.dir = ai.dir or 1
    if e.x > ai.home_x + range then ai.dir = -1 elseif e.x < ai.home_x - range then ai.dir = 1 end
    if ai.blocked then
      ai.dir = -ai.dir
      ai.blocked = false
    end
    move_toward(e, e.x + ai.dir * 10, e.y, speed * 0.6)
  else
    ai.wt = (ai.wt or 0) - ai.dt
    if ai.wt <= 0 then
      local r = ai.range or 48
      local rng = e.world and e.world.ai_rng
      local u1 = rng and rng:float() or math.random()
      local u2 = rng and rng:float() or math.random()
      ai.gx, ai.gy = ai.home_x + (u1 * 2 - 1) * r, ai.home_y + (ai.topdown and (u2 * 2 - 1) * r or 0)
      ai.wt = 1.5 + u2 * 1.5
    end
    if math.abs((ai.gx or e.x) - e.x) > 2 or (ai.topdown and math.abs((ai.gy or e.y) - e.y) > 2) then
      move_toward(e, ai.gx, ai.gy, speed * 0.5)
    else
      stop(e)
    end
  end
end

local function melee(e, ai, dt, speed, target)
  local sight, reach = ai.sight or 100, ai.reach or 16
  local d2 = target and dist2(e, target) or math.huge
  local s = ai.state
  if s == "windup" then
    stop(e)
    if ai.t >= (ai.windup or 0.35) then
      set_state(e, "attack")
      if target and dist2(e, target) <= (reach * 1.5) ^ 2 then e:emit("ai_attack", target) end
    end
  elseif s == "attack" then
    stop(e)
    if ai.t >= (ai.active or 0.1) then set_state(e, "recover") end
  elseif s == "recover" then
    stop(e)
    if ai.t >= (ai.recover or 0.6) then
      if target then token(e, target, false) end
      set_state(e, "idle")
    end
  elseif target and d2 <= sight * sight then
    if d2 <= reach * reach then
      if token(e, target) then
        set_state(e, "windup")
        e.flip = target.x < e.x
      else
        stop(e)
        set_state(e, "wait")
      end
    else
      set_state(e, "chase")
      move_toward(e, target.x, target.y, speed)
    end
  else
    set_state(e, "idle")
    idle_move(e, ai, speed)
  end
end

local function ranged(e, ai, dt, speed, target)
  ai.cd = math.max(0, (ai.cd or 0) - dt)
  local d2 = target and dist2(e, target) or math.huge
  local sight = ai.sight or 160
  if not target or d2 > sight * sight then
    set_state(e, "idle")
    idle_move(e, ai, speed)
    return
  end
  local mn, mx = ai.min or 40, ai.max or 110
  if d2 < mn * mn then
    set_state(e, "retreat")
    move_toward(e, target.x, target.y, speed, true)
  elseif d2 > mx * mx then
    set_state(e, "chase")
    move_toward(e, target.x, target.y, speed)
  else
    set_state(e, "aim")
    stop(e)
    e.flip = target.x < e.x
    if ai.cd <= 0 then
      ai.cd = ai.cooldown or 1.2
      e:emit("ai_shoot", target)
    end
  end
end

---Advance e.ai one tick.
function M.update(e, dt)
  local ai = e.ai
  if not ai or e._dead then return end
  ai.dt = dt
  ai.state = ai.state or "idle"
  ai.t = (ai.t or 0) + dt
  local speed = e.speed or 40
  local target = find_target(e)
  local kind = ai.kind or "melee"
  if kind == "flee" then
    local h = e.health
    local low = h and h.hp <= (h.max or h.hp) * (ai.flee_at or 0.3)
    if low and target then
      set_state(e, "flee")
      move_toward(e, target.x, target.y, speed * 1.2, true)
      return
    end
    kind = "melee"
  end
  if kind == "wander" or kind == "patrol" then
    idle_move(e, ai, speed)
  elseif kind == "ranged" then
    ranged(e, ai, dt, speed, target)
  else
    melee(e, ai, dt, speed, target)
  end
end

---Tell a patrolling entity it bumped into something (call from on_collide when hit.nx ~= 0).
function M.bumped(e) if e.ai then e.ai.blocked = true end end

return M
