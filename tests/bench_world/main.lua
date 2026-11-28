-- Large-world benchmark (`zig build bench`, best with -Doptimize=ReleaseFast):
--   moon2d tests/bench_world --headless --frames 700 [-- strict]
-- A 400x400-cell island with 50k props and 3k wandering creatures, one anchor walking in a circle
-- and a camera-sized view. Measures world:update and world:draw (CPU side; headless skips the
-- GPU) for a chunked world, then for the same entities in a plain world (the old path), and prints
-- one JSON line. With `strict`, exceeding the Phase 1 budgets (tick 4 ms, draw 8 ms) fails the run.

local W = moon.world
local COLS, ROWS, TILE = 400, 400, 64
local PROPS, MOBS = 50000, 3000
local WARMUP, TICKS = 30, 300
local strict = false
for _, a in ipairs(moon.sys.args()) do if a == "strict" then strict = true end end

local img = moon.gfx.new_image(64, 144, function(x, y) return ((x + y) % 7 == 0) and 0x2f9e5aff or 0x38b764ff end)
W.terrain_type("b_water", { id = 1, solid = true, image = img, base = { { x = 0, y = 0 } }, edges = { x = 0, y = 16 }, corners = { x = 0, y = 80 }, frame = 16 })
W.terrain_type("b_grass", { id = 2, image = img, base = { { x = 0, y = 0 }, { x = 16, y = 0 } }, edges = { x = 0, y = 16 }, corners = { x = 0, y = 80 }, frame = 16, priority = 1 })
W.terrain_type("b_forest", { id = 3, image = img, base = { { x = 32, y = 0 } }, edges = { x = 0, y = 16 }, corners = { x = 0, y = 80 }, frame = 16, priority = 2 })
local sprite = moon.gfx.new_image(14, 18, function() return 0x257179ff end)
W.prop_kind("b_tree", { id = 1, image = sprite, scale = 4, body = { w = 16, h = 10 }, hp = 5 })
W.prop_kind("b_tuft", { id = 2, image = sprite, scale = 2, hp = 1 })

W.prefab("b_mob", {
  tags = { "mob" }, body = { w = 10, h = 6 }, shape = { w = 10, h = 8, color = 0xf4f4f4ff },
  speed = 40, dx = 0, dy = 0, think = 0,
  update = function(e, dt)
    e.think = e.think - dt
    if e.think <= 0 then
      e.think = 0.5 + math.random() * 1.5
      local a = math.random() * 6.2831853
      e.dx, e.dy = math.cos(a), math.sin(a)
    end
    e:move(e.dx * e.speed * dt, e.dy * e.speed * dt)
  end,
})
W.prefab("b_walker", { anchor = true, always_active = true, body = { w = 12, h = 8 }, shape = { w = 12, h = 14, color = 0xef7d57ff }, t = 0 })

local spec = {
  cols = COLS, rows = ROWS, tile = TILE, ocean = "b_water",
  regions = 60,
  biomes = {
    { name = "meadow", weight = 2, ground = "b_grass", props = { { kind = "b_tuft", spacing = 0.7, chance = 0.8 } } },
    { name = "forest", weight = 2, ground = "b_forest", props = { { kind = "b_tree", spacing = 0.75, chance = 0.95 } } },
  },
}

local function percentile(list, p)
  local s = {}
  for i, v in ipairs(list) do s[i] = v end
  table.sort(s)
  return s[math.max(1, math.floor(#s * p + 0.5))]
end

local function avg(list)
  local t = 0
  for _, v in ipairs(list) do t = t + v end
  return t / #list
end

-- land cells to drop creatures and extra props on
local function land_points(w, n, rng)
  local out = {}
  local tries = 0
  while #out < n and tries < n * 50 do
    tries = tries + 1
    local x, y = rng:float(0, COLS * TILE), rng:float(0, ROWS * TILE)
    local name = w:terrain_at(x, y)
    if name and name ~= "b_water" then out[#out + 1] = { x, y } end
  end
  return out
end

local function measure(w, walker, view_w, view_h)
  local ups, draws = {}, {}
  local cx, cy = walker.x, walker.y
  for i = 1, WARMUP + TICKS do
    walker.t = walker.t + 1 / 60
    walker:set_pos(cx + math.cos(walker.t * 0.3) * 900, cy + math.sin(walker.t * 0.3) * 900)
    if w.space then w:set_anchor_points({ walker.x, walker.y }) end
    local t0 = moon.sys.clock()
    w:update(1 / 60)
    local t1 = moon.sys.clock()
    w.view = { x = walker.x - view_w / 2, y = walker.y - view_h / 2, w = view_w, h = view_h }
    w:draw()
    local t2 = moon.sys.clock()
    if i > WARMUP then
      ups[#ups + 1] = (t1 - t0) * 1000
      draws[#draws + 1] = (t2 - t1) * 1000
    end
  end
  return { update_avg = avg(ups), update_p95 = percentile(ups, 0.95), draw_avg = avg(draws), draw_p95 = percentile(draws, 0.95) }
end

function moon.load()
  local rng = moon.rng.new(12345)
  math.randomseed(1)
  local t0 = moon.sys.clock()
  local w = W.new({ chunk = 512, active_radius = 2 })
  local gen = moon.worldgen.generate(w, spec, 7)
  -- top up to the target prop count
  local store = w:props()
  local missing = PROPS - store:count()
  if missing > 0 then
    for _, pt in ipairs(land_points(w, missing, rng)) do w:place("b_tuft", pt[1], pt[2]) end
  end
  local gen_ms = (moon.sys.clock() - t0) * 1000
  for _, pt in ipairs(land_points(w, MOBS, rng)) do w:spawn("b_mob", { x = pt[1], y = pt[2] }) end
  local walker = w:spawn("b_walker", { x = gen.spawn.x, y = gen.spawn.y })
  local chunked = measure(w, walker, 480, 270)
  chunked.awake = w._n_active
  chunked.props_drawn = w.props_drawn
  chunked.entities_drawn = w.drawn

  -- the same creatures in a plain world (no index, no sleeping, no culling): the old path
  math.randomseed(1)
  local plain = W.new()
  local rng2 = moon.rng.new(12345)
  for _, pt in ipairs(land_points(w, MOBS, rng2)) do plain:spawn("b_mob", { x = pt[1], y = pt[2] }) end
  local walker2 = plain:spawn("b_walker", { x = gen.spawn.x, y = gen.spawn.y })
  local base = measure(plain, walker2, 480, 270)

  -- worst case: every creature crowded around the player, all awake and most of them on screen
  math.randomseed(1)
  local dense = W.new({ chunk = 512, active_radius = 2 })
  local rng3 = moon.rng.new(99)
  for _ = 1, MOBS do
    dense:spawn("b_mob", { x = gen.spawn.x + rng3:float(-1200, 1200), y = gen.spawn.y + rng3:float(-700, 700) })
  end
  local walker3 = dense:spawn("b_walker", { x = gen.spawn.x, y = gen.spawn.y })
  local crowded = measure(dense, walker3, 1920, 1080)
  crowded.awake = dense._n_active
  crowded.entities_drawn = dense.drawn

  local result = {
    world = { cols = COLS, rows = ROWS, props = store:count(), entities = #w.entities, gen_ms = gen_ms },
    chunked = chunked, crowded = crowded, plain = base,
    budget = { update_ms = 4, draw_ms = 8 },
  }
  print("bench " .. moon.json.encode(result))
  local over = chunked.update_p95 > 4 or chunked.draw_p95 > 8 or crowded.update_p95 > 4 or crowded.draw_p95 > 8
  if strict and over then
    error(("bench: over budget (update p95 %.2f ms, draw p95 %.2f ms)"):format(chunked.update_p95, chunked.draw_p95))
  end
  moon.sys.quit()
end
