-- A thug: walks up to the hero, winds up a punch (readable startup frames), gets knocked around.
local action = moon.action
local combat = require("combat")

local function setup(e) e._runner = action.runner(combat.thug_moves, e) end

return {
  tags = { "enemy", "fighter" },
  team = "thugs",
  body = { w = 10, h = 26 },
  vel = { x = 0, y = 0, drag = 6 },
  health = { hp = 10, max = 10 },
  facing = -1,
  speed = 38,
  stun = 0, flash = 0, cooldown = 1,
  points = 100,

  on_spawn = function(e)
    setup(e)
    e.cooldown = 0.6 + (e.id % 4) * 0.3   -- not all at once
  end,
  on_load = setup,

  update = function(e, dt)
    local r = e._runner
    e.stun = math.max(0, e.stun - dt)
    e.flash = math.max(0, e.flash - dt)
    e.cooldown = math.max(0, e.cooldown - dt)
    local p = e.world:find("player")
    if p and e.stun <= 0 and not r:playing() then
      local dx = p.x - e.x
      e.facing = dx > 0 and 1 or -1
      if math.abs(dx) > 22 then
        e:move(e.facing * e.speed * dt, 0)
      elseif e.cooldown <= 0 then
        r:play("punch")
        e.cooldown = 1.4
      end
    end
    r:update(dt)
    local mx = r:motion()
    if mx then e:move(mx * e.facing * dt, 0) end
  end,

  on_death = function(e)
    moon.app.state.score = moon.app.state.score + e.points
    moon.effects.burst("impact", 20, e.x, e.y - 14)
  end,

  draw = function(e)
    local g = moon.gfx
    local r = e._runner
    local windup = r:playing("punch") and r:phase() == "startup"
    g.set_color(e.flash > 0 and 0xffffffff or (windup and 0xef7d57ff or 0xb13e53ff))
    g.rect("fill", e.x - 6, e.y - 26, 12, 20)
    g.circle("fill", e.x, e.y - 30, 5)
    if r:phase() == "active" then
      g.set_color(0xffcd75ff)
      g.circle("fill", e.x + e.facing * 18, e.y - 17, 3)
    end
    g.set_color(0x333c57ff)
    g.rect("fill", e.x - 6, e.y - 6, 5, 6)
    g.rect("fill", e.x + 1, e.y - 6, 5, 6)
    moon.hud.bar(e.x - 8, e.y - 40, 16, 2, e.health.hp, e.health.max, { color = 0xe04040ff })
    g.set_color("white")
  end,
}
