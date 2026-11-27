-- A co-op hero. The server room runs apply_input for every player; each client runs it for its own
-- hero right away (prediction) and the server's snapshots correct it. Swings only land on the server.
local kit = moon.kit
local rules = require("rules")

return {
  tags = { "player" },
  body = { w = 10, h = 8 },
  sync = { "x", "y", "flip", "hp", "max_hp", "swing_t", "down", "color" },
  speed = 72, cooldown = 0, swing_t = 0, down = 0, flash = 0, invuln = 0,
  hp = 30, max_hp = 30, color = 0x41a6f6ff,

  on_spawn = function(e) e.stats = kit.stats.new({ atk = 4, def = 1, max_hp = 30 }, { hp = "max_hp" }) end,

  apply_input = function(e, input, dt)
    e.cooldown = math.max(0, e.cooldown - dt)
    e.swing_t = math.max(0, e.swing_t - dt)
    if e.down > 0 then return end
    local x, y = input.x or 0, input.y or 0
    if x ~= 0 then e.flip = x < 0 end
    local n = (x ~= 0 and y ~= 0) and 0.7071 or 1
    e:move(x * e.speed * n * dt, y * e.speed * n * dt)
    if input.attack and not e.held_attack and e.cooldown <= 0 then
      e.cooldown, e.swing_t = 0.4, 0.15
      if not e.world.mirror then rules.swing(e, 18) end
    end
    e.held_attack = input.attack == true
  end,

  update = function(e, dt)             -- server side
    e.flash = math.max(0, e.flash - dt)
    e.invuln = math.max(0, e.invuln - dt)
    if e.down > 0 then
      e.down = e.down - dt
      if e.down <= 0 then
        kit.stats.fill(e.stats, "hp")
        e.invuln = 1.5
      end
    end
    e.hp, e.max_hp = kit.stats.pool(e.stats, "hp")
  end,

  on_down = function(e) e.down, e.invuln = 3, 3 end,

  draw = function(e)
    local g = moon.gfx
    if e.down > 0 then
      g.set_color(0x333c57ff)
      g.ellipse("fill", e.x, e.y - 2, 6, 3)
      g.set_color("white")
      return
    end
    local dir = e.flip and -1 or 1
    g.set_color(0x1a1c2c80)
    g.ellipse("fill", e.x, e.y, 5, 2)
    g.set_color(e.color)
    g.rect("fill", e.x - 4, e.y - 9, 8, 8, 2)
    g.set_color(0xffcd75ff)
    g.circle("fill", e.x, e.y - 12, 4)
    g.set_color(0x1a1c2cff)
    g.point(e.x + dir * 2, e.y - 13)
    if e.swing_t > 0 then
      g.set_color(0xf4f4f4c0)
      g.arc("line", e.x + dir * 6, e.y - 7, 10, dir > 0 and -1.2 or math.pi - 1.2, dir > 0 and 1.2 or math.pi + 1.2)
    end
    moon.hud.bar(e.x - 7, e.y - 20, 14, 2, e.hp, e.max_hp, { color = 0xa7f070ff })
    g.set_color("white")
  end,
}
