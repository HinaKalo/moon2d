-- Cross-target determinism check. The same simulation must produce the same hash on desktop and in
-- the browser (wasm), or replays and rollback netcode desync between them.
--
--   zig-out/bin/moon2d tests/determinism --headless --frames 2      (part of `zig build test`)
--   zig build web-smoke -Dtarget=wasm32-emscripten -Dgame=tests/determinism
--
-- It mixes everything gameplay code computes with: Lua math (the transcendental functions go through
-- src/core/detmath.zig), easing curves, seeded random streams, swept AABB physics, path finding and
-- flow fields, and a generated large world (moon.gen noise and Poisson discs, terrain, props, chunk
-- sleeping and spatial queries). A mismatch raises an error; both runners report it as a failure.

local EXPECTED = "a75864a6f5ca7f14"

local h = 0xcbf29ce484222325
local function mix_bytes(s)
  for i = 1, #s do
    h = (h ~ s:byte(i)) * 0x100000001b3
  end
end
local function mix(v)
  if math.type(v) == "float" then
    mix_bytes(string.pack("<d", v))
  elseif math.type(v) == "integer" then
    mix_bytes(string.pack("<j", v))
  else
    mix_bytes(tostring(v))
  end
end

-- one entry per Lua math operation, hashed separately so a mismatch names the function
local MATH = {
  { "sin", function(i, x) return math.sin(x) end },
  { "cos", function(i, x) return math.cos(x) end },
  { "tan", function(i, x) return math.tan(x * 0.5) end },
  { "exp", function(i, x) return math.exp(x * 0.1) end },
  { "log", function(i, x) return math.log(i * 0.731) end },
  { "log2", function(i, x) return math.log(i, 2) end },
  { "log10", function(i, x) return math.log(i, 10) end },
  { "atan2", function(i, x) return math.atan(x, 0.5) end },
  { "atan", function(i, x) return math.atan(x) end },
  { "asin", function(i, x) return math.asin(((i % 200) - 100) / 101) end },
  { "acos", function(i, x) return math.acos(((i % 150) - 75) / 76) end },
  { "sqrt", function(i, x) return math.sqrt(i * 1.5) end },
  { "fmod", function(i, x) return math.fmod(x, 0.77) end },
  { "pow", function(i, x) return (i * 0.37) ^ 1.7 end },
  { "pow2", function(i, x) return 2 ^ (x * 0.2) end },
  { "cube", function(i, x) return x ^ 3 end },
  { "floor", function(i, x) return math.floor(x * 10) / 3 end },
  { "tostring", function(i, x) return tonumber(tostring(x * 1.1)) end },
  { "math.random", function(i, x)
    if i == 1 then math.randomseed(42, 7) end
    return math.random() + math.random(1, 1000) + math.random(0)
  end },
}

local function lua_math(parts)
  for _, op in ipairs(MATH) do
    local before = h
    h = 0xcbf29ce484222325
    for i = 1, 2000 do mix(op[2](i, (i - 1000) * 0.0137)) end
    parts[#parts + 1] = string.format("%s=%08x", op[1], h & 0xffffffff)
    h = (before ~ h) * 0x100000001b3
  end
  mix(math.sin(1e22)); mix(math.cos(123456789.125)); mix(math.exp(-700)); mix(math.log(1e-300))
end

local function easing()
  local ease = moon.tween.ease
  local names = {}
  for name in pairs(ease) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    for i = 0, 64 do mix(ease[name](i / 64)) end
  end
end

local function random()
  local r = moon.rng.new(12345)
  for _ = 1, 500 do
    mix(r:float()); mix(r:normal(3, 2)); mix(r:int(1, 1000))
  end
  mix(r:weighted({ a = 1, b = 2.5, c = 0.25 }))
  for i = 1, 50 do mix(moon.rng.noise(i * 0.31, i * 0.17)); mix(moon.rng.fbm(i * 0.1, 3.3, 4)) end
end

local function physics()
  local w = moon.physics.world({ cell_size = 32 })
  local cells = {}
  for y = 0, 15 do
    for x = 0, 19 do
      cells[#cells + 1] = (y == 15 or x == 0 or x == 19 or (y == 9 and x > 4 and x < 12)) and 1 or 0
    end
  end
  w:set_tiles(20, 16, 16, 16, cells, { solid = { 1 } })
  local bodies = {}
  for i = 1, 12 do bodies[i] = { id = w:add(20 + i * 18, 20 + (i % 3) * 30, 10, 14, { kind = "actor" }), vx = (i % 5) - 2.3, vy = 0 } end
  for tick = 1, 600 do
    for _, b in ipairs(bodies) do
      b.vy = math.min(b.vy + 0.25, 6)
      local _, _, hits = w:move(b.id, b.vx * math.cos(tick * 0.05), b.vy)
      if hits then
        for _, hit in ipairs(hits) do
          if hit.ny ~= 0 then b.vy = -b.vy * 0.6 end
          if hit.nx ~= 0 then b.vx = -b.vx end
        end
      end
    end
  end
  for _, b in ipairs(bodies) do
    local x, y = w:rect(b.id)
    mix(x); mix(y)
  end
end

local function paths()
  for _, topology in ipairs({ "square4", "square8", "hex_odd_r" }) do
    local g = moon.path.grid(24, 18, { topology = topology })
    for i = 0, 17 do if i ~= 9 then g:set(11, i, 0) end end
    g:set(5, 5, 3)
    local route, cost = g:find(1, 1, 22, 16)
    mix(cost)
    for _, c in ipairs(route) do mix(c.x); mix(c.y) end
    local flow = g:flow({ { x = 20, y = 3 } })
    for y = 0, 17, 3 do for x = 0, 23, 3 do mix(flow:dist(x, y) or -1) end end
  end
end

local function large_world()
  local W = moon.world
  W.terrain_type("d_water", { id = 1, solid = true })
  W.terrain_type("d_land", { id = 2 })
  W.terrain_type("d_wood", { id = 3, cost = 2 })
  W.prop_kind("d_tree", { id = 1, hp = 3, body = { w = 10, h = 6 }, becomes = "d_stump" })
  W.prop_kind("d_stump", { id = 2, hp = 1, regrow = { after = 0.5, into = "d_tree" } })
  W.prop_kind("d_bush", { id = 3, hp = 1 })
  W.prefab("d_mob", {
    body = { w = 8, h = 6 },
    update = function(e, dt)
      local t = e.world.tick * 0.05
      e:move(moon.rng.noise(e.id * 0.37, t) * 60 * dt, moon.rng.noise(t, e.id * 0.41) * 60 * dt)
    end,
    on_wake = function(e, secs) e.slept_for = (e.slept_for or 0) + secs end,
  })
  W.prefab("d_hero", { anchor = true, body = { w = 10, h = 8 } })
  local w = W.new({ chunk = 256, active_radius = 1 })
  local r = moon.worldgen.generate(w, {
    cols = 64, rows = 64, tile = 32, ocean = "d_water", regions = 6,
    biomes = {
      { name = "land", weight = 2, ground = "d_land", props = { { kind = "d_bush", spacing = 1.5, chance = 0.5 } } },
      { name = "wood", weight = 2, ground = "d_wood", props = { { kind = "d_tree", spacing = 1.2 } } },
    },
  }, 1234)
  mix(r.spawn.x); mix(r.spawn.y); mix(r.props)
  local rng = moon.rng.new(77)
  for _ = 1, 150 do
    local x, y = rng:float(0, 64 * 32), rng:float(0, 64 * 32)
    if w:terrain_at(x, y) ~= "d_water" then w:spawn("d_mob", { x = x, y = y }) end
  end
  local hero = w:spawn("d_hero", { x = r.spawn.x, y = r.spawn.y })
  for tick = 1, 240 do
    hero:set_pos(r.spawn.x + math.cos(tick * 0.03) * 500, r.spawn.y + math.sin(tick * 0.03) * 500)
    w:update(1 / 60)
    if tick % 40 == 0 then
      local id = w:props_near(hero.x, hero.y, 400, "d_tree")[1]
      if id then w:hit_prop(id, 5, hero) end
    end
  end
  mix(w:hash())
  mix(w._n_active)
  for _, e in ipairs(w:near(hero.x, hero.y, 300)) do mix(e.id); mix(e.x); mix(e.y) end
  for _, id in ipairs(w:props_near(hero.x, hero.y, 300)) do mix(id) end
  local cells = w.terrain:cells()
  local d = moon.gen.distance(64, 64, cells, 1)
  for i = 1, #d, 37 do mix(d[i]) end
end

function moon.load()
  -- each part is hashed on its own too, so a mismatch points at the culprit
  local parts = {}
  local total = 0
  for _, part in ipairs({ { "math", lua_math }, { "easing", easing }, { "random", random },
                          { "physics", physics }, { "paths", paths }, { "world", large_world } }) do
    h = 0xcbf29ce484222325
    part[2](parts)
    parts[#parts + 1] = string.format("%s=%016x", part[1], h)
    total = (total ~ h) * 0x100000001b3
  end
  local got = string.format("%016x", total)
  print("determinism " .. table.concat(parts, " "))
  print("determinism hash " .. got)
  if got ~= EXPECTED then
    error("determinism: hash " .. got .. " differs from the recorded " .. EXPECTED)
  end
  moon.sys.quit()
end
