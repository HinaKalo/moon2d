-- A slime (moon.kit.ai melee template): wanders, chases what it sees, winds up, lunges.
-- In single player they only come out at night; the co-op room keeps them out all the time.
local kit = moon.kit
local rules = require("rules")

return {
  tags = { "enemy" },
  body = { w = 12, h = 8 },
  speed = 26,
  ai = { kind = "melee", topdown = true, sight = 80, reach = 14, windup = 0.5, recover = 0.8 },
  sync = { "x", "y", "flip", "hp", "max_hp", "windup", "hidden" },   -- what co-op clients see
  flash = 0, hp = 12, max_hp = 12,

  on_spawn = function(e) e.stats = kit.stats.new({ atk = 3, def = 0, max_hp = 12 }, { hp = "max_hp" }) end,

  update = function(e, dt)
    e.flash = math.max(0, e.flash - dt)
    if e.hidden then return end
    kit.ai.update(e, dt)
    e.hp, e.max_hp = kit.stats.pool(e.stats, "hp")
    e.windup = e.ai.state == "windup" or nil
  end,

  on_ai_attack = function(e, target)
    if not target.stats then return end
    local hit = kit.combat.damage(e.stats, target.stats, { power = 1, variance = 0.2 }, rules.rng)
    rules.hurt(target, hit.amount, e)
  end,

  on_death = function(e)
    rules.drop(e.world, "slime", e.x, e.y)
    if moon._room then return end          -- in the co-op server room: no player records here
    if moon.online.ready then
      moon.online.unlock("first_slime")
      moon.online.unlock("slime_hunter", (moon.prefs.get("slimes", 0)) + 1)
    end
    moon.prefs.set("slimes", moon.prefs.get("slimes", 0) + 1)
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color(e.flash > 0 and 0xffffffff or (e.windup and 0xa7f070ff or 0x38b764ff))
    g.ellipse("fill", e.x, e.y - 4, 7, e.windup and 6 or 5)
    g.set_color(0x1a1c2cff)
    g.point(e.x - 2, e.y - 5)
    g.point(e.x + 2, e.y - 5)
    if e.hp < e.max_hp then moon.hud.bar(e.x - 7, e.y - 14, 14, 2, e.hp, e.max_hp, { color = 0xe04040ff }) end
    g.set_color("white")
  end,
}
