-- moon.kit.combat — damage from attacker and defender stats (moon.kit.stats blocks).
--
--   local hit = moon.kit.combat.damage(a.stats, d.stats, { power = 10, element = "fire" }, rng)
--   hit.amount, hit.crit, hit.element, hit.raw
--
-- Default formula (replace it with combat.formula = function(att, def, spec, rng) ... end):
--   raw     = spec.power + atk * (spec.scale or 1)                       atk = stat "atk"
--   reduced = raw * 100 / (100 + def * (1 - spec.pierce))                def = stat "def"
--   amount  = reduced * (1 - resist_<element>) * crit multiplier * variance, at least spec.min (1)
--   crit chance = spec.crit + stat "crit"; multiplier = spec.crit_mult or stat "crit_mult" or 1.5
--   variance = 1 +- spec.variance (e.g. 0.1)
-- rng is a moon.rng stream (deterministic), or nil for math.random.

local stats = require("moon.kit.stats")

local M = {}

local function roll(rng)
  if rng then return rng:float() end
  return math.random()
end

local function stat(s, name)
  if not s then return 0 end
  return stats.get(s, name)
end

function M.default_formula(att, def, spec, rng)
  spec = spec or {}
  local raw = (spec.power or 0) + stat(att, spec.stat or "atk") * (spec.scale or 1)
  local defense = stat(def, "def") * (1 - (spec.pierce or 0))
  local amount = raw * 100 / (100 + math.max(0, defense))
  local resist = 0
  if spec.element then resist = stat(def, "resist_" .. spec.element) end
  amount = amount * (1 - math.max(-1, math.min(1, resist)))
  local crit = false
  local chance = (spec.crit or 0) + stat(att, "crit")
  if chance > 0 and roll(rng) < chance then
    crit = true
    local mult = spec.crit_mult or (att and att.base.crit_mult) or 1.5
    amount = amount * mult
  end
  if spec.variance and spec.variance > 0 then
    amount = amount * (1 + (roll(rng) * 2 - 1) * spec.variance)
  end
  amount = math.max(spec.min or 1, math.floor(amount + 0.5))
  if raw <= 0 then amount = 0 end
  return { amount = amount, crit = crit, element = spec.element, raw = raw, resisted = resist }
end

M.formula = M.default_formula

---Compute a hit. Returns { amount, crit, element, raw, resisted }.
function M.damage(att, def, spec, rng)
  return M.formula(att, def, spec, rng)
end

---Apply a hit to a stat block's pool (default "hp"). Returns the remaining value and whether it hit 0.
function M.apply(def_stats, hit, pool)
  local left = stats.change(def_stats, pool or "hp", -hit.amount)
  return left, left <= 0
end

return M
