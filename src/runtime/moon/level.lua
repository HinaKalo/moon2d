-- moon.level — fill a moon.world from a map: tiles become collision, entities become prefabs.
--
--   local lv = moon.level.load(W, "forest")       -- levels/forest.ldtk | .tmj | .lua
--   lv:draw(cam)                                  -- tile layers (moon.app draws it behind the world)
--   lv.width, lv.height, lv.tile                  -- size in pixels, grid size
--
-- LDtk / Tiled: the IntGrid (or a tile layer named in opts.solid_layer) becomes the physics grid;
-- values listed in opts.solid (default: every non-zero value) are solid, opts.oneway are one-way
-- platforms. Each map entity spawns the prefab with its name (or lowercased name, or opts.prefabs
-- [name]); its fields become entity fields, and (x, y) is the entity's bottom-center.
--
-- Lua levels (levels/<name>.lua returns a table):
--   { tile = 16, legend = { ["#"] = "wall", ["^"] = "spike", P = "player" },   -- "wall" is solid
--     map = { "##########",
--             "#P   ^   #",
--             "##########" },
--     entities = { { "chest", x = 40, y = 32, item = "key" } } }
-- Legend values that name a prefab spawn it in that cell; "wall" (or opts.walls) marks solid cells,
-- "oneway" one-way cells. Without a tileset, solid cells draw as flat blocks (prototyping).

local M = {}

local Level = {}
Level.__index = Level

local function find_source(name)
  if type(name) ~= "string" then return nil end
  if moon.fs.exists(name) then return name end
  for _, ext in ipairs({ ".ldtk", ".tmj", ".json", ".lua" }) do
    local p = "levels/" .. name .. ext
    if moon.fs.exists(p) then return p end
  end
  local assets = moon.assets
  if assets and assets.has(name, "map") then return assets.map(name) end
  return nil
end

local function prefab_for(name, opts)
  local w = moon.world
  if opts.prefabs and opts.prefabs[name] then return opts.prefabs[name] end
  if w.prefabs[name] then return name end
  local lower = name:lower()
  if w.prefabs[lower] then return lower end
  local snake = name:gsub("(%l)(%u)", "%1_%2"):lower()
  if w.prefabs[snake] then return snake end
  return nil
end

local function spawn_entities(lv, world, opts)
  for _, ent in ipairs(lv.map:entities()) do
    local prefab = prefab_for(ent.name, opts)
    if prefab then
      local props = {}
      for k, v in pairs(ent.fields or {}) do props[k] = v end
      props.x = ent.x + (ent.w or 0) / 2
      props.y = ent.y + (ent.h or 0)
      props.map_id = ent.id
      local e = world:spawn(prefab, props)
      lv.spawned[#lv.spawned + 1] = e
    elseif not opts.quiet then
      moon.sys.log("warn", ("level: no prefab for map entity '%s' (entities/%s.lua?)"):format(ent.name, ent.name:lower()))
    end
  end
end

local function load_map(world, path, opts)
  local map = moon.tilemap.load(path, opts.level)
  local lv = setmetatable({ map = map, spawned = {}, path = path, world = world }, Level)
  lv.width, lv.height = map:size()
  lv.tile = map:tile_size()
  -- collision from the first IntGrid layer (or the named one)
  local layer_name = opts.solid_layer
  if not layer_name then
    for _, l in ipairs(map:layers()) do
      if l.kind == "intgrid" or l.kind == "IntGrid" then layer_name = l.name break end
    end
  end
  if layer_name and world then
    local cells, cols, rows, size, ox, oy = map:grid(layer_name)
    local solid = opts.solid
    if not solid then
      local set = {}
      for _, v in ipairs(cells) do if v ~= 0 then set[v] = true end end
      for _, v in ipairs(opts.oneway or {}) do set[v] = nil end
      solid = {}
      for v in pairs(set) do solid[#solid + 1] = v end
      table.sort(solid)
    end
    world:_physics():set_tiles(cols, rows, size, size, cells, { x = ox, y = oy, solid = solid, oneway = opts.oneway })
    lv.collision = { cells = cells, cols = cols, rows = rows, size = size }
  end
  if world and not opts.skip_entities then spawn_entities(lv, world, opts) end
  lv.background = map:background()
  lv.properties = map:properties()
  return lv
end

local function load_lua(world, spec, opts)
  local size = spec.tile or opts.tile or 16
  local legend = spec.legend or {}
  local rows = spec.map or {}
  local lv = setmetatable({ spec = spec, spawned = {}, tile = size, blocks = {}, world = world }, Level)
  local cols = 0
  for _, r in ipairs(rows) do cols = math.max(cols, utf8.len(r) or #r) end
  lv.width, lv.height = cols * size, #rows * size
  local walls = opts.walls or { wall = true, solid = true }
  local cells = {}
  for cy = 1, #rows do
    local x = 0
    for _, code in utf8.codes(rows[cy]) do
      local ch = utf8.char(code)
      local what = legend[ch]
      local v = 0
      if what == "oneway" then
        v = 2
      elseif what and walls[what] then
        v = 1
      end
      cells[#cells + 1] = v
      if v ~= 0 then lv.blocks[#lv.blocks + 1] = { x = x * size, y = (cy - 1) * size, kind = v == 1 and "solid" or "oneway", ch = ch } end
      if what and v == 0 and world and not opts.skip_entities then
        local prefab = prefab_for(what, opts)
        if prefab then
          lv.spawned[#lv.spawned + 1] = world:spawn(prefab, { x = x * size + size / 2, y = cy * size, cell_x = x, cell_y = cy - 1 })
        elseif not opts.quiet then
          moon.sys.log("warn", ("level: legend '%s' = '%s' is not a prefab"):format(ch, tostring(what)))
        end
      end
      x = x + 1
    end
    for _ = x + 1, cols do cells[#cells + 1] = 0 end
  end
  if world and #rows > 0 then
    world:_physics():set_tiles(cols, #rows, size, size, cells, { solid = { 1 }, oneway = { 2 } })
  end
  lv.collision = { cells = cells, cols = cols, rows = #rows, size = size }
  if world and not opts.skip_entities then
    for _, d in ipairs(spec.entities or {}) do
      local props = {}
      for k, v in pairs(d) do if k ~= 1 then props[k] = v end end
      lv.spawned[#lv.spawned + 1] = world:spawn(d[1] or d.prefab, props)
    end
  end
  lv.background = spec.background
  lv.properties = spec.properties or {}
  lv.colors = spec.colors or {}
  return lv
end

---Load a level into `world` (or nil to only read the map). src: name under levels/, a path, or a
---Lua level table. opts: level (LDtk level), solid, oneway, solid_layer, prefabs, walls, quiet,
---skip_entities (tiles only: the entities come from a save).
function M.load(world, src, opts)
  opts = opts or {}
  if type(src) == "table" then return load_lua(world, src, opts) end
  local path = find_source(src)
  if not path then error("level: cannot find '" .. tostring(src) .. "' (levels/" .. tostring(src) .. ".ldtk|.tmj|.lua)", 2) end
  if path:match("%.lua$") then
    local chunk = assert(load(assert(moon.fs.read(path)), "@" .. path, "t", {}))
    local lv = load_lua(world, chunk(), opts)
    lv.path = path
    return lv
  end
  return load_map(world, path, opts)
end

---Draw the tile layers (culled to the camera's view when `cam` is given).
function Level:draw(cam)
  if self.map then
    self.map:draw(nil, cam and cam:visible(16) or nil)
    return
  end
  local g = moon.gfx
  local s = self.tile
  local v = cam and cam:visible(s) or nil
  for _, b in ipairs(self.blocks) do
    if v and (b.x + s < v.x or b.y + s < v.y or b.x > v.x + v.w or b.y > v.y + v.h) then goto continue end
    g.set_color(self.colors[b.ch] or (b.kind == "solid" and 0x3a4466ff or 0x5d6d9aff))
    if b.kind == "solid" then
      g.rect("fill", b.x, b.y, s, s)
    else
      g.rect("fill", b.x, b.y, s, math.max(2, s / 4))
    end
    ::continue::
  end
  g.set_color("white")
end

---Cell value at a world position (0 = empty). Reads the world's live collision grid, so cells
---changed with physics:set_tile are seen here too.
function Level:cell(x, y)
  local w = self.world
  if w and w.physics and self.collision then
    return (w.physics:tile_at(x, y))
  end
  local c = self.collision
  if not c then return 0 end
  local cx, cy = math.floor(x / c.size), math.floor(y / c.size)
  if cx < 0 or cy < 0 or cx >= c.cols or cy >= c.rows then return 0 end
  return c.cells[cy * c.cols + cx + 1] or 0
end

return M
