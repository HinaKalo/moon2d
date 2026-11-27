local kit = moon.kit
local rules = require("rules")

kit.abilities.define("slash", { cooldown = 0.35 })

return {
  tags = { "player" },
  body = { w = 10, h = 8 },

  on_spawn = function(e)
    e.stats = kit.stats.new({ atk = 4, def = 1, max_hp = 40, speed = 70 }, { hp = "max_hp" })
    e.inventory = kit.inventory.new(15)
    e.equipment = kit.equipment.new({ "weapon", "charm" })
    e.abilities = kit.abilities.new({ "slash" })
    kit.inventory.add(e.inventory, "potion", 2)
  end,

  -- equipment bonuses are stat modifiers: rebuild them after loading a save
  on_load = function(e) kit.equipment.refresh(e.equipment, e.stats) end,

  update = function(e, dt)
    kit.abilities.update(e.abilities, dt)
    e.invuln = math.max(0, (e.invuln or 0) - dt)
    e.flash = math.max(0, (e.flash or 0) - dt)
    local x, y = moon.input.vector("left", "right", "up", "down")
    if x ~= 0 then e.flip = x < 0 end
    local speed = kit.stats.get(e.stats, "speed")
    e:move(x * speed * dt, y * speed * dt)
    if moon.input.pressed("attack", 6) and kit.abilities.use(e.abilities, "slash", e.stats, e) then
      moon.input.consume("attack")
      rules.swing(e, 20)
    end
    if moon.input.pressed("potion") and kit.inventory.remove(e.inventory, "potion", 1) == 1 then
      kit.stats.change(e.stats, "hp", 15)
      moon.hud.toast("+15 HP")
    end
  end,

  draw = function(e)
    local g = moon.gfx
    g.set_color((e.flash or 0) > 0 and 0xffffffff or 0xffcd75ff)
    g.rect("fill", e.x - 5, e.y - 14, 10, 14)
    if kit.abilities.remaining(e.abilities, "slash") > 0.2 then
      g.set_color(0xf4f4f4a0)
      g.circle("line", e.x + (e.flip and -12 or 12), e.y - 7, 9)
    end
    g.set_color("white")
  end,

  on_hurt = function(e) e.invuln = 0.6 end,

  on_death = function(e)
    moon.app.go("gameover", { lines = { "Gold: " .. moon.app.state.gold } })
  end,
}
