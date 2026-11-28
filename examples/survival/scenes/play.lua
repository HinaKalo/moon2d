-- The island: generated from the spec below (moon.worldgen), a chunked world (only what is near
-- the player is simulated), day and night with lights, and a HUD with the bag and hunger.
local art = require("art")
local inventory = moon.kit.inventory
local g = moon.gfx

local function arg_number(name, default)
  local args = moon.sys.args()
  for i, a in ipairs(args) do
    if a == name and tonumber(args[i + 1]) then return tonumber(args[i + 1]) end
  end
  return default
end

local SIZE = arg_number("size", 200)

local spec = {
  cols = SIZE, rows = SIZE, tile = 64, ocean = "water",
  land = { scale = 56, octaves = 4, island = 0.8, threshold = -0.3 },
  regions = math.max(8, SIZE * SIZE // 1800),
  biomes = {
    { name = "meadow", weight = 3, ground = "grass",
      props = { { kind = "tuft", spacing = 0.9, chance = 0.55, variants = 3 },
                { kind = "bush", spacing = 2.6, chance = 0.35 },
                { kind = "tree", spacing = 3, chance = 0.25, variants = 2 } },
      spawns = { { prefab = "rabbit", count = { 2, 5 } } } },
    { name = "forest", weight = 3, ground = "forest",
      props = { { kind = "tree", spacing = 0.85, chance = 0.85, variants = 2 },
                { kind = "sapling", spacing = 3, chance = 0.3 } } },
    { name = "rocklands", weight = 1, ground = "rocky",
      props = { { kind = "rock", spacing = 1.6, chance = 0.6, variants = 2 } } },
    { name = "beach", weight = 1, ground = "sand",
      props = { { kind = "rock", spacing = 3, chance = 0.3, variants = 2 } } },
  },
  roads = { ground = "road", chance = 0.7 },
  start = { biome = "meadow", clear = 3 },
}

-- replays and the test driver check this every 60 ticks
function moon.hash()
  local w = moon.app.world()
  return w and w:hash() or 0
end

local DAY = 180 -- seconds per day

return {
  world = { chunk = 512, active_radius = 2 },
  worldgen = function(self, args)
    local s = moon.pack.copy(spec)
    s.seed = arg_number("seed", nil)
    return s
  end,
  camera = { follow = "player", smooth = 10 },
  state = { time = 0.3, clock = 0 },

  load = function(self)
    if not self.world:find("player") then
      local sp = self.state.spawn
      self.world:spawn("player", { x = sp.x, y = sp.y })
    end
    self.lights = moon.fx.lights({ ambient = 0x101830ff })
    self.torch = self.lights:add({ radius = 220, color = 0xffd890ff, intensity = 1 })
    -- the minimap: one pixel per cell
    local palette = {}
    for name, def in pairs(moon.world.terrain_types) do
      if def.color then palette[self.world:terrain_id(name)] = def.color end
    end
    local cols, rows = self.world.terrain:size()
    self.map = g.new_image(cols, rows, self.world.terrain:rgba(palette))
  end,

  update = function(self, dt)
    local st = self.state
    st.clock = st.clock + dt
    local before = st.time
    st.time = (st.time + dt / DAY) % 1
    if st.time < before then
      moon.app.state.day = (moon.app.state.day or 1) + 1
      moon.hud.toast("Day " .. moon.app.state.day)
    end
  end,

  hud = function(self)
    local w = self.world
    local p = w:find("player")
    -- night: darkness, with the player's torch
    local k = (math.cos((self.state.time - 0.25) * math.pi * 2) + 1) / 2 -- 1 at noon
    if k < 0.95 and p then
      local u = moon.util
      self.lights:set_ambient(g.rgba(u.lerp(0.06, 1, k), u.lerp(0.08, 1, k), u.lerp(0.2, 1, k), 1))
      self.lights:set(self.torch, { x = p.x, y = p.y - 20, on = k < 0.6 })
      self.lights:draw(self.camera:view())
    end
    if not p then return end
    -- bag
    local x = 6
    for _, s in ipairs(inventory.items(p.inv)) do
      g.set_color(0x1a1c2cc0)
      g.rect("fill", x, 246, 20, 20)
      g.set_color("white")
      local img = art.icon(s.id)
      local iw, ih = img:size()
      g.draw(img, x + 10, 262, 0, 2, 2, iw / 2, ih)
      g.print(tostring(s.n), x + 12, 256)
      x = x + 22
    end
    -- hunger and the day
    moon.hud.bar(6, 6, 80, 6, p.hunger, 100, { color = 0xef7d57ff })
    g.print(("Day %d"):format(moon.app.state.day or 1), 6, 14)
    -- minimap with the player
    local cols, rows = w.terrain:size()
    local scale = 72 / cols
    g.set_color(0xffffffd0)
    g.draw(self.map, 480 - 78, 6, 0, scale, scale)
    g.set_color(0xffffffff)
    g.rect("fill", 480 - 78 + p.x / 64 * scale - 1, 6 + p.y / 64 * scale - 1, 3, 3)
    if moon.debug_stats then
      g.print(("ents %d awake %d drawn %d props %d/%d"):format(#w.entities, w._n_active or 0, w.drawn or 0,
        w.props_drawn or 0, w:props():count()), 6, 26)
    end
  end,
}
