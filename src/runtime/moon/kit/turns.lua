-- moon.kit.turns — turn-based battles: initiative order, commands, damage through moon.kit.combat,
-- and plug-in modules that change the rules.
--
--   local b = moon.kit.turns.new({
--     actors = { { id = "hero", side = "party", stats = moon.kit.stats.new({ atk = 8, def = 3, speed = 6, max_hp = 40 }, { hp = "max_hp" }) },
--                { id = "slime", side = "enemy", stats = ... } },
--     modules = { moon.kit.turns.modules.one_more },     -- optional rule plug-ins
--     rng = moon.rng.new(seed),
--   })
--   local actor = moon.kit.turns.current(b)              -- whose turn it is
--   local result = moon.kit.turns.act(b, { kind = "attack", target = "slime" })   -- or { kind = "skill", ... }
--   moon.kit.turns.over(b)                               -- nil, or the winning side
--   b.log                                                -- list of lines describing what happened
--
-- Commands: attack (power 0 + atk), defend (halves damage until the actor's next turn), wait, and
-- custom kinds through turns.commands[kind] = function(b, actor, cmd) ... return result end.
-- Order: highest stat "speed" first each round (ties by actor order).
-- Module hooks (all optional): on_battle_start(b), order(b, list) -> list, modify_damage(b, actor,
-- target, hit), on_action(b, actor, cmd, result), on_turn_end(b, actor), extra_commands(b, actor) -> list.

local stats = require("moon.kit.stats")
local combat = require("moon.kit.combat")

local M = { commands = {}, modules = {} }

local function hook(b, name, ...)
  for _, m in ipairs(b.mods) do
    if m[name] then m[name](b, ...) end
  end
end

local function by_id(b, id)
  for _, a in ipairs(b.actors) do if a.id == id then return a end end
end
M.actor = by_id

local function alive(a) return a.stats and not stats.empty(a.stats, "hp") end
M.alive = alive

local function new_round(b)
  b.round = b.round + 1
  local list = {}
  for i, a in ipairs(b.actors) do if alive(a) then list[#list + 1] = { a = a, i = i } end end
  table.sort(list, function(x, y)
    local sx, sy = stats.get(x.a.stats, "speed"), stats.get(y.a.stats, "speed")
    if sx ~= sy then return sx > sy end
    return x.i < y.i
  end)
  local order = {}
  for i, v in ipairs(list) do order[i] = v.a.id end
  for _, m in ipairs(b.mods) do
    if m.order then order = m.order(b, order) or order end
  end
  b.order, b.turn = order, 1
end

function M.new(opts)
  local b = {
    actors = opts.actors or {}, mods = opts.modules or {}, rng = opts.rng, round = 0,
    order = {}, turn = 1, log = {}, defending = {}, extra_turn = false,
  }
  hook(b, "on_battle_start")
  new_round(b)
  M._skip_dead(b)
  return b
end

function M._skip_dead(b)
  local guard = 0
  while M.over(b) == nil do
    guard = guard + 1
    if guard > 1000 then return end
    if b.turn > #b.order then new_round(b) end
    local a = by_id(b, b.order[b.turn])
    if a and alive(a) then return end
    b.turn = b.turn + 1
  end
end

---The actor whose turn it is (nil when the battle is over).
function M.current(b)
  if M.over(b) then return nil end
  return by_id(b, b.order[b.turn])
end

---Living actors of a side (or not of a side with opposite = true).
function M.side(b, side, opposite)
  local out = {}
  for _, a in ipairs(b.actors) do
    if alive(a) and ((a.side == side) ~= (opposite == true)) then out[#out + 1] = a end
  end
  return out
end

---The winning side when only one side has living actors, else nil.
function M.over(b)
  local sides = {}
  local n = 0
  for _, a in ipairs(b.actors) do
    if alive(a) and not sides[a.side] then
      sides[a.side] = true
      n = n + 1
    end
  end
  if n == 1 then return next(sides) end
  if n == 0 then return "none" end
  return nil
end

---Commands available to the current actor (base ones plus modules' extra_commands).
function M.available(b)
  local a = M.current(b)
  if not a then return {} end
  local list = { "attack", "defend", "wait" }
  for k in pairs(M.commands) do list[#list + 1] = k end
  for _, m in ipairs(b.mods) do
    if m.extra_commands then
      for _, c in ipairs(m.extra_commands(b, a) or {}) do list[#list + 1] = c end
    end
  end
  return list
end

---Deal damage from actor to target with a combat spec; modules may change the hit. Returns the hit.
function M.hit(b, actor, target, spec)
  local h = combat.damage(actor.stats, target.stats, spec, b.rng)
  if b.defending[target.id] then h.amount = math.floor(h.amount / 2) end
  for _, m in ipairs(b.mods) do
    if m.modify_damage then m.modify_damage(b, actor, target, h) end
  end
  stats.change(target.stats, "hp", -h.amount)
  b.log[#b.log + 1] = ("%s hits %s for %d%s"):format(actor.id, target.id, h.amount, h.crit and " (critical)" or "")
  if not alive(target) then b.log[#b.log + 1] = target.id .. " falls" end
  return h
end

---Perform a command for the current actor and advance the turn. Returns the result table.
function M.act(b, cmd)
  local actor = M.current(b)
  if not actor then return nil, "over" end
  b.defending[actor.id] = nil
  local result = { kind = cmd.kind }
  if cmd.kind == "attack" then
    local target = by_id(b, cmd.target)
    if not target or not alive(target) then return nil, "target" end
    result.hit = M.hit(b, actor, target, cmd.spec or { power = 0 })
    result.target = target.id
  elseif cmd.kind == "defend" then
    b.defending[actor.id] = true
    b.log[#b.log + 1] = actor.id .. " defends"
  elseif cmd.kind == "wait" then
    b.log[#b.log + 1] = actor.id .. " waits"
  elseif M.commands[cmd.kind] then
    result = M.commands[cmd.kind](b, actor, cmd) or result
  else
    return nil, "unknown command"
  end
  hook(b, "on_action", actor, cmd, result)
  hook(b, "on_turn_end", actor)
  if b.extra_turn then
    b.extra_turn = false
  else
    b.turn = b.turn + 1
  end
  M._skip_dead(b)
  return result
end

-- ------------------------------------------------------------------ example modules

---"One more": a critical hit grants the attacker another action right away.
M.modules.one_more = {
  modify_damage = function(b, actor, target, hit)
    if hit.crit then b.extra_turn = true end
  end,
}

---Weakness: targets take double damage from their weak element (actor.weak = "fire").
M.modules.weakness = {
  modify_damage = function(b, actor, target, hit)
    if hit.element and target.weak == hit.element then hit.amount = hit.amount * 2 end
  end,
}

return M
