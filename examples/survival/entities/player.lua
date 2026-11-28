-- The survivor: walks, gathers the nearest prop in reach, picks up drops, gets hungry.
-- `e.ctl = { x, y, act }` (set by a test driver or a bot) replaces the controls for a tick.
local art = require("art")
local gather = require("gather")
local inventory = moon.kit.inventory
local g = moon.gfx

return {
  tags = { "player" },
  anchor = true,           -- keeps the chunks around it awake
  always_active = true,
  body = { w = 16, h = 10 },
  speed = 150, facing = 1, walk = 0, hunger = 100, cooldown = 0, gathered = 0,

  on_spawn = function(e)
    e.inv = e.inv or inventory.new(15)
  end,

  update = function(e, dt)
    local ctl = e.ctl
    local mx = ctl and ctl.x or moon.input.axis("left", "right")
    local my = ctl and ctl.y or moon.input.axis("up", "down")
    local act = ctl and ctl.act or moon.input.down("act")
    e.ctl = nil
    local len = math.sqrt(mx * mx + my * my)
    if len > 1 then mx, my = mx / len, my / len end
    e.moving = len > 0.1
    if e.moving then
      e:move(mx * e.speed * dt, my * e.speed * dt)
      if mx ~= 0 then e.facing = mx < 0 and -1 or 1 end
      e.walk = e.walk + dt
    end
    e.cooldown = math.max(0, e.cooldown - dt)
    if act and e.cooldown == 0 then
      local hit = gather.gather(e.world, e, 52)
      if not hit then
        -- or a creature
        for _, r in ipairs(e.world:near(e.x, e.y, 40, "critter")) do
          r:damage(1, e)
          hit = r.prefab
          break
        end
      end
      if hit then
        e.cooldown = 0.35
        e.gathered = e.gathered + 1
      end
    end
    -- drops nearby fly into the bag
    for _, d in ipairs(e.world:near(e.x, e.y - 4, 36, "drop")) do
      local added = inventory.add(e.inv, d.item, 1)
      if added > 0 then d:kill() end
    end
    -- hunger: a full belly lasts four minutes; eat when it runs low
    e.hunger = math.max(0, e.hunger - dt * 100 / 240)
    if e.hunger < 40 then
      for _, food in ipairs({ "berries", "meat" }) do
        local item = moon.data.find("items", food)
        if inventory.remove(e.inv, food, 1) > 0 then
          e.hunger = math.min(100, e.hunger + item.food)
          break
        end
      end
    end
  end,

  draw = function(e)
    local frame = e.moving and (math.floor(e.walk * 8) % 2) or 0
    local fw, fh = art.hero_size[1], art.hero_size[2]
    g.set_color(0x00000050)
    g.ellipse("fill", e.x, e.y, 14, 5)
    g.set_color("white")
    g.draw_quad(art.hero(), frame * fw, 0, fw, fh, e.x, e.y, 0, 3 * e.facing, 3, fw / 2, fh)
  end,
}
