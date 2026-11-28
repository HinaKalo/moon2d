-- moon.worldgen — whole worlds from a data spec, deterministic for a seed.
--
--   local result = moon.worldgen.generate(world, {
--     cols = 300, rows = 300, tile = 64,
--     ocean = "water",                                   -- terrain type around the land (nil: no sea)
--     land = { scale = 56, octaves = 4, island = 0.8, threshold = -0.3 },
--     regions = 40,                                      -- areas, each gets a biome
--     biomes = {
--       { name = "meadow", weight = 3, ground = "grass",
--         props = { { kind = "grass_tuft", spacing = 1.5, chance = 0.6, variants = 3 } },
--         spawns = { { prefab = "rabbit_hole", count = { 1, 3 } } } },
--       { name = "forest", weight = 2, ground = "forest_floor",
--         props = { { kind = "tree", spacing = 1.2, variants = 3, stages = { 0, 2 } } } },
--     },
--     roads = { ground = "road" },                       -- paths joining every region (optional)
--     start = { biome = "meadow", clear = 3 },           -- spawn region and a prop-free radius (cells)
--     pieces = { { biome = "forest", count = 2, place = function(ctx, cx, cy) ... end } },
--   }, seed)
--   result.spawn = { x, y }  result.regions = { { id, biome, cx, cy, size }... }
--
-- Steps: fractal noise with an island falloff decides land; only the largest landmass is kept
-- (no unreachable islands); Poisson-disc seeds split it into Voronoi regions; regions get biomes by
-- weight; the terrain is written (ground per biome, ocean, roads along A* paths of a minimum
-- spanning tree between regions); props are scattered with Poisson discs per biome; prefabs spawn
-- per region; set pieces run last. Spacing and radii are in cells. Every random choice comes from
-- one moon.rng stream and moon.gen (integer PRNG), so a seed always builds the same world.

local M = {}

local function weighted(rng, list, key)
  local total = 0
  for _, v in ipairs(list) do total = total + (v[key] or 1) end
  local r = rng:float() * total
  for _, v in ipairs(list) do
    r = r - (v[key] or 1)
    if r < 0 then return v end
  end
  return list[#list]
end

local function range(rng, v, default)
  if v == nil then return default end
  if type(v) == "number" then return v end
  return rng:int(v[1], v[2])
end

---Generate a world into `world` (it gets a terrain, props and entities). Returns the result table.
function M.generate(world, spec, seed)
  local gen = moon.gen
  local rng = moon.rng.new(seed or 1)
  local cols, rows, tile = spec.cols, spec.rows, spec.tile or 64
  local n = cols * rows
  local ctx = { world = world, spec = spec, rng = rng, cols = cols, rows = rows, tile = tile, seed = seed }

  -- land: noise with an island falloff, then the largest connected landmass only
  local land = {}
  if spec.ocean then
    local lopts = spec.land or {}
    local noise = gen.noise_grid(cols, rows, {
      seed = rng:int(1, 2147483647), scale = lopts.scale or 56, octaves = lopts.octaves or 4,
      island = lopts.island or 0.8,
    })
    local threshold = lopts.threshold or -0.3
    for i = 1, n do land[i] = noise[i] > threshold and 1 or 0 end
    local labels, sizes = gen.regions(cols, rows, land)
    local best, best_size = 0, -1
    -- the size of every label that is land (the regions of water are labelled too)
    local land_size = {}
    for i = 1, n do
      if land[i] == 1 then
        local lb = labels[i]
        land_size[lb] = sizes[lb]
      end
    end
    for lb, size in pairs(land_size) do
      if size > best_size or (size == best_size and lb < best) then best, best_size = lb, size end
    end
    for i = 1, n do land[i] = (land[i] == 1 and labels[i] == best) and 1 or 0 end
  else
    for i = 1, n do land[i] = 1 end
  end
  ctx.land = land

  -- regions: Poisson-disc seeds on land, Voronoi cells
  local want = spec.regions or 30
  local land_cells = 0
  for i = 1, n do land_cells = land_cells + land[i] end
  if land_cells == 0 then error("worldgen: no land (raise land.threshold or lower island)", 2) end
  local spacing = math.sqrt(land_cells / want) * 0.75
  local pts = gen.poisson(cols, rows, math.max(1, spacing), { seed = rng:int(1, 2147483647) })
  local seeds = {}
  for i = 1, #pts, 2 do
    local cx, cy = math.floor(pts[i]), math.floor(pts[i + 1])
    if land[cy * cols + cx + 1] == 1 and #seeds / 2 < want then
      seeds[#seeds + 1] = cx
      seeds[#seeds + 1] = cy
    end
  end
  if #seeds == 0 then
    -- tiny land: one region at the first land cell
    for i = 1, n do
      if land[i] == 1 then
        seeds = { (i - 1) % cols, (i - 1) // cols }
        break
      end
    end
  end
  local region_of = gen.voronoi(cols, rows, seeds, land)
  local regions = {}
  for r = 1, #seeds / 2 do
    regions[r] = { id = r, cx = seeds[r * 2 - 1], cy = seeds[r * 2], size = 0, cells = {} }
  end
  for i = 1, n do
    local r = region_of[i]
    if r > 0 then
      local reg = regions[r]
      reg.size = reg.size + 1
      reg.cells[#reg.cells + 1] = i - 1
    end
  end
  ctx.regions, ctx.region_of = regions, region_of

  -- biomes: the start region (nearest the centre) gets spec.start.biome, the rest by weight
  local biomes = spec.biomes or {}
  if #biomes == 0 then error("worldgen: spec.biomes is empty", 2) end
  local by_name = {}
  for _, b in ipairs(biomes) do by_name[b.name] = b end
  local start = spec.start or {}
  local start_region, best_d = regions[1], math.huge
  for _, reg in ipairs(regions) do
    local dx, dy = reg.cx - cols / 2, reg.cy - rows / 2
    local d = dx * dx + dy * dy
    if d < best_d then start_region, best_d = reg, d end
  end
  for _, reg in ipairs(regions) do
    if reg == start_region and start.biome and by_name[start.biome] then
      reg.biome = by_name[start.biome]
    else
      reg.biome = weighted(rng, biomes, "weight")
    end
  end
  ctx.start_region = start_region

  -- terrain
  local ter = world.terrain
  if not ter then ter = world:make_terrain({ cols = cols, rows = rows, tile = tile, layers = spec.layers }) end
  local ocean_id = spec.ocean and world:terrain_id(spec.ocean) or 0
  local ground_ids = {}
  for _, b in ipairs(biomes) do ground_ids[b.name] = world:terrain_id(b.ground) end
  local cells = {}
  for i = 1, n do
    local r = region_of[i]
    cells[i] = r > 0 and ground_ids[regions[r].biome.name] or ocean_id
  end

  -- roads along A* paths of a minimum spanning tree between region seeds
  if spec.roads and #regions > 1 then
    local road_id = world:terrain_id(spec.roads.ground)
    local grid = moon.path.grid(cols, rows, { topology = "square4" })
    local blocked = {}
    for i = 1, n do blocked[i] = land[i] == 1 and 0 or 1 end
    grid:load(blocked)
    local in_tree, edges = { [1] = true }, {}
    for _ = 2, #regions do
      local ba, bb, bd = nil, nil, math.huge
      for a = 1, #regions do
        if in_tree[a] then
          for b = 1, #regions do
            if not in_tree[b] then
              local dx, dy = regions[a].cx - regions[b].cx, regions[a].cy - regions[b].cy
              local d = dx * dx + dy * dy
              if d < bd then ba, bb, bd = a, b, d end
            end
          end
        end
      end
      in_tree[bb] = true
      edges[#edges + 1] = { ba, bb }
    end
    local chance = spec.roads.chance or 1
    for _, e in ipairs(edges) do
      if rng:float() < chance then
        local a, b = regions[e[1]], regions[e[2]]
        local path = grid:find(a.cx, a.cy, b.cx, b.cy)
        if path then
          cells[a.cy * cols + a.cx + 1] = road_id
          for _, step in ipairs(path) do cells[step.y * cols + step.x + 1] = road_id end
        end
      end
    end
    ctx.road_id = road_id
  end
  ter:load(cells, 1)
  ctx.cells = cells

  -- spawn point: centre of the start region's seed cell
  local spawn = { x = (start_region.cx + 0.5) * tile, y = (start_region.cy + 0.5) * tile }
  ctx.spawn = spawn
  local clear = (start.clear or 0) * tile

  -- props: Poisson discs per biome entry, kept on that biome's own ground
  local placed = 0
  for _, b in ipairs(biomes) do
    local gid = ground_ids[b.name]
    for _, ps in ipairs(b.props or {}) do
      local pts2 = gen.poisson(cols * tile, rows * tile, (ps.spacing or 2) * tile, { seed = rng:int(1, 2147483647) })
      local chance = ps.chance or 1
      local variants = ps.variants or 1
      for i = 1, #pts2, 2 do
        local x, y = pts2[i], pts2[i + 1]
        local cx, cy = x // tile, y // tile
        local ci = cy * cols + cx + 1
        local roll = rng:float()
        if cells[ci] == gid and roll < chance then
          local dx, dy = x - spawn.x, y - spawn.y
          if dx * dx + dy * dy >= clear * clear then
            world:place(ps.kind, x, y, {
              variant = variants > 1 and rng:int(0, variants - 1) or 0,
              stage = ps.stages and rng:int(ps.stages[1], ps.stages[2]) or 0,
            })
            placed = placed + 1
          end
        end
      end
    end
  end

  -- spawns per region
  local spawned = 0
  for _, reg in ipairs(regions) do
    for _, sp in ipairs(reg.biome.spawns or {}) do
      local count = range(rng, sp.count, 1)
      for _ = 1, count do
        if #reg.cells > 0 then
          local ci = reg.cells[rng:int(1, #reg.cells)]
          local cx, cy = ci % cols, ci // cols
          local x, y = (cx + 0.5) * tile, (cy + 0.5) * tile
          local dx, dy = x - spawn.x, y - spawn.y
          if dx * dx + dy * dy >= clear * clear or reg ~= start_region then
            world:spawn(sp.prefab, { x = x, y = y })
            spawned = spawned + 1
          end
        end
      end
    end
  end

  -- set pieces
  for _, piece in ipairs(spec.pieces or {}) do
    local candidates = {}
    for _, reg in ipairs(regions) do
      if (not piece.biome or reg.biome.name == piece.biome) and reg ~= start_region then
        candidates[#candidates + 1] = reg
      end
    end
    for _ = 1, range(rng, piece.count, 1) do
      if #candidates == 0 then break end
      local k = rng:int(1, #candidates)
      local reg = table.remove(candidates, k)
      piece.place(ctx, reg.cx, reg.cy, reg)
    end
  end

  local out_regions = {}
  for i, reg in ipairs(regions) do
    out_regions[i] = { id = reg.id, biome = reg.biome.name, cx = reg.cx, cy = reg.cy, size = reg.size }
  end
  return { spawn = spawn, regions = out_regions, props = placed, spawned = spawned, start = start_region.id }
end

return M
