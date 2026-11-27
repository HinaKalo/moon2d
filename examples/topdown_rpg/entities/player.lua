-- You: walk, talk (E), swing (J), drink potions (Q). Stats, bag and the attack cooldown are kits.
local kit = moon.kit
local rules = require("rules")
local L = moon.locale

kit.abilities.define("swing", { cooldown = 0.4 })

return {
  tags = { "player" },
  body = { w = 10, h = 8 },
  step = 0, flash = 0, invuln = 0,

  on_spawn = function(e)
    e.stats = kit.stats.new({ atk = 4, def = 1, max_hp = 30, speed = 70 }, { hp = "max_hp" })
    e.inventory = kit.inventory.new(12)
    e.abilities = kit.abilities.new({ "swing" })
    kit.inventory.add(e.inventory, "potion", 1)
  end,

  update = function(e, dt)
    kit.abilities.update(e.abilities, dt)
    e.flash = math.max(0, e.flash - dt)
    e.invuln = math.max(0, e.invuln - dt)
    local scene = moon.app.current()
    if scene.talking and scene:talking() then return end
    local x, y = moon.input.vector("left", "right", "up", "down")
    if x ~= 0 then e.flip = x < 0 end
    if x ~= 0 or y ~= 0 then e.step = e.step + dt * 10 end
    local speed = kit.stats.get(e.stats, "speed")
    e:move(x * speed * dt, y * speed * dt)
    if moon.input.pressed("attack", 6) and kit.abilities.use(e.abilities, "swing", e.stats, e) then
      moon.input.consume("attack")
      e.swing_t = 0.15
      if rules.swing(e, 18) > 0 then moon.feel.kick(e.flip and -2 or 2, 0) end
    end
    e.swing_t = math.max(0, (e.swing_t or 0) - dt)
    if moon.input.pressed("potion") then
      if kit.inventory.remove(e.inventory, "potion", 1) == 1 then
        kit.stats.change(e.stats, "hp", 15)
        moon.hud.toast(L.t("ui.potion"))
      else
        moon.hud.toast(L.t("ui.no_potion"))
      end
    end
  end,

  on_hurt = function(e) e.invuln = 0.7 end,

  on_death = function()
    moon.app.go("gameover", { lines = { L.t("ui.gold", { n = moon.app.state.gold }) } })
  end,

  draw = function(e)
    local g = moon.gfx
    if e.invuln > 0 and math.floor(e.invuln * 20) % 2 == 0 then return end
    local bob = math.floor(math.sin(e.step) * 1.2)
    local dir = e.flip and -1 or 1
    g.set_color(0x1a1c2c80)
    g.ellipse("fill", e.x, e.y, 5, 2)
    g.set_color(e.flash > 0 and 0xffffffff or 0x41a6f6ff)
    g.rect("fill", e.x - 4, e.y - 9 + bob, 8, 8, 2)
    g.set_color(0xffcd75ff)
    g.circle("fill", e.x, e.y - 12 + bob, 4)
    g.set_color(0x1a1c2cff)
    g.point(e.x + dir * 2, e.y - 13 + bob)
    if (e.swing_t or 0) > 0 then
      g.set_color(0xf4f4f4c0)
      g.arc("line", e.x + dir * 6, e.y - 7, 10, dir > 0 and -1.2 or math.pi - 1.2, dir > 0 and 1.2 or math.pi + 1.2)
    end
    g.set_color("white")
  end,
}
