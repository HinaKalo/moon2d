-- The hero (LDtk entity "Player"). moon.platformer does the feel (coyote time, jump buffer,
-- variable height, one-way drop-through); the prefab follows its controller and reacts to what it
-- touches: triggers fire on_touch(player) on the coin, slime and goal prefabs.
local art = require("art")
local sfx = require("sounds")

local function make_anim()
  local sheet = moon.anim.sheet(art.sheet(art.hero_frames, art.palette), 12, 14)
  return moon.anim.new(sheet, {
    idle = { frames = { 1 }, fps = 1 },
    run = { frames = { 2, 1, 3, 1 }, fps = 12, events = { [1] = "step", [3] = "step" } },
    jump = { frames = { 4 }, fps = 1 },
    fall = { frames = { 5 }, fps = 1 },
  }, "idle")
end

-- runtime parts (not saved): the controller lives in the world's physics, the animation draws
local function setup(e)
  local spawn_x, spawn_y = e.spawn_x or e.x - 4, e.spawn_y or e.y - 13
  e.spawn_x, e.spawn_y = spawn_x, spawn_y
  e._ctl = moon.platformer.new(e.world:_physics(), spawn_x, spawn_y, 8, 13, { mask = 1 + 4 + 8 + 16, layer = 2, data = e.id })
  e._anim = make_anim()
  e._anim.on_event = function(name)
    if name == "step" and e._ctl.on_ground then moon.effects.burst("dust", 1, e.x, e.y) end
  end
end

return {
  tags = { "player" },
  sx = 1, sy = 1, deaths = 0, coins = 0, time = 0,

  on_spawn = setup,
  on_load = setup,

  update = function(e, dt)
    local p = e._ctl
    e.time = e.time + dt
    p:update(dt, {
      x = moon.input.axis("left", "right"),
      jump = moon.input.pressed("jump"),
      jump_held = moon.input.down("jump"),
      down = moon.input.down("down"),
    })
    e.x, e.y = p.x + 4, p.y + 13
    if p.jumped then
      sfx.jump:play({ pitch = 0.95 + math.random() * 0.1 })
      e.sx, e.sy = 0.7, 1.3
      moon.effects.burst("dust", 4, e.x, e.y)
    end
    if p.landed then
      e.sx, e.sy = 1.3, 0.75
      moon.effects.burst("dust", 6, e.x, e.y)
    end
    e.sx = moon.util.damp(e.sx, 1, 14, dt)
    e.sy = moon.util.damp(e.sy, 1, 14, dt)
    for _, h in ipairs(p.hits or {}) do
      local other = h.kind == "trigger" and h.data and e.world:get(h.data)
      if other and other.on_touch then
        other:on_touch(e)
        if e.respawned then e.respawned = nil return end
      end
    end
    -- spikes (IntGrid value 3) and falling out of the level
    local scene = moon.app.current()
    local v = e.world:_physics():tile_at(e.x, e.y + 1)
    if (v == 3 and p.on_ground) or e.y > scene.level.height + 32 then e:hurt() end
    e._anim:play(p.state == "wall" and "fall" or p.state)
    e._anim:update(dt)
  end,

  hurt = function(e)
    sfx.hurt:play()
    moon.app.current().camera:add_trauma(0.6)
    e.deaths = e.deaths + 1
    moon.effects.burst("sparkle", 30, e.x, e.y - 6)
    e._ctl:teleport(e.spawn_x, e.spawn_y)
    e.x, e.y = e.spawn_x + 4, e.spawn_y + 13
    e.respawned = true
  end,

  draw = function(e)
    local px, py = e._ctl:position(moon.sys.alpha())
    e._anim:draw(px + 4, py + 13, { ox = 6, oy = 14, sx = e.sx, sy = e.sy, flip_x = e._ctl.facing < 0 })
  end,
}
