local kit = moon.kit
local rules = require("rules")

return {
  tags = { "enemy" },
  body = { w = 12, h = 8 },
  speed = 28,
  -- moon.kit.ai: wander, chase what it sees, wind up, attack, recover (plain data: saves with it)
  ai = { kind = "melee", topdown = true, sight = 90, reach = 14, windup = 0.45, recover = 0.7 },

  on_spawn = function(e) e.stats = kit.stats.new({ atk = 3, def = 0, max_hp = 12 }, { hp = "max_hp" }) end,

  update = function(e, dt)
    e.flash = math.max(0, (e.flash or 0) - dt)
    kit.ai.update(e, dt)
  end,

  on_ai_attack = function(e, target)
    local hit = kit.combat.damage(e.stats, target.stats, { power = 1, variance = 0.2 }, rules.rng)
    rules.hurt(target, hit.amount, e)
  end,

  on_death = function(e) rules.drop(e.world, "slime", e.x, e.y) end,

  draw = function(e)
    local g = moon.gfx
    local windup = e.ai.state == "windup"
    g.set_color((e.flash or 0) > 0 and 0xffffffff or (windup and 0xa7f070ff or 0x38b764ff))
    g.ellipse("fill", e.x, e.y - 4, 7, windup and 6 or 5)
    local cur, max = kit.stats.pool(e.stats, "hp")
    if cur < max then moon.hud.bar(e.x - 7, e.y - 14, 14, 2, cur, max, { color = 0xe04040ff }) end
    g.set_color("white")
  end,
}
