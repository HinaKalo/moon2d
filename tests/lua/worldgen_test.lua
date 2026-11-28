-- moon.gen and moon.worldgen: native helpers, and whole worlds that come out the same for a seed
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local W = moon.world

W.terrain_type("wg_water", { id = 11, solid = true })
W.terrain_type("wg_grass", { id = 12 })
W.terrain_type("wg_forest", { id = 13, cost = 2 })
W.terrain_type("wg_road", { id = 14 })
W.prop_kind("wg_tree", { hp = 3, body = { w = 12, h = 8 } })
W.prop_kind("wg_tuft", { hp = 1 })
W.prefab("wg_den", { tags = { "den" } })

local spec = {
  cols = 96, rows = 96, tile = 32, ocean = "wg_water",
  land = { scale = 24, octaves = 3, island = 1.2, threshold = -0.1 },
  regions = 12,
  biomes = {
    { name = "meadow", weight = 2, ground = "wg_grass",
      props = { { kind = "wg_tuft", spacing = 2, chance = 0.5, variants = 3 } } },
    { name = "forest", weight = 2, ground = "wg_forest",
      props = { { kind = "wg_tree", spacing = 1.5, variants = 2 } },
      spawns = { { prefab = "wg_den", count = { 0, 1 } } } },
  },
  roads = { ground = "wg_road" },
  start = { biome = "meadow", clear = 3 },
}

describe("moon.gen", function()
  it("makes Poisson discs that keep their distance", function()
    local pts = moon.gen.poisson(400, 300, 20, { seed = 7 })
    expect(#pts > 100).to_be(true)
    for i = 1, math.min(#pts, 120), 2 do
      for j = i + 2, math.min(#pts, 120), 2 do
        local dx, dy = pts[i] - pts[j], pts[i + 1] - pts[j + 1]
        expect(dx * dx + dy * dy >= 400 - 1e-6).to_be(true)
      end
    end
    local again = moon.gen.poisson(400, 300, 20, { seed = 7 })
    expect(moon.pack.hash(again)).to_be(moon.pack.hash(pts))
  end)

  it("labels voronoi cells, regions and distances", function()
    local v = moon.gen.voronoi(10, 1, { 0, 0, 9, 0 })
    expect(v[1]).to_be(1)
    expect(v[10]).to_be(2)
    local labels, sizes = moon.gen.regions(4, 1, { 1, 1, 0, 1 })
    expect(labels[1]).to_be(labels[2])
    expect(#sizes).to_be(3)
    local d = moon.gen.distance(5, 1, { 0, 0, 7, 0, 0 }, 7)
    expect(d[1]).to_be(2)
    expect(d[3]).to_be(0)
    local g = moon.gen.noise_grid(16, 16, { seed = 3, island = 1 })
    expect(#g).to_be(256)
    expect(g[1] < g[16 * 8 + 8] + 1).to_be(true)
  end)
end)

describe("moon.worldgen", function()
  it("builds the same world for the same seed", function()
    local w1 = W.new({ chunk = 512 })
    local r1 = moon.worldgen.generate(w1, spec, 42)
    local w2 = W.new({ chunk = 512 })
    local r2 = moon.worldgen.generate(w2, spec, 42)
    expect(w1:hash()).to_be(w2:hash())
    expect(r1.props).to_be(r2.props)
    expect(r1.props > 50).to_be(true)
    local w3 = W.new({ chunk = 512 })
    moon.worldgen.generate(w3, spec, 43)
    expect(w3:hash() ~= w1:hash()).to_be(true)
  end)

  it("puts the spawn on land with a clearing, and keeps one landmass", function()
    local w = W.new({ chunk = 512 })
    local r = moon.worldgen.generate(w, spec, 9)
    local name = w:terrain_at(r.spawn.x, r.spawn.y)
    expect(name == "wg_grass" or name == "wg_road").to_be(true)
    expect(#w:props_near(r.spawn.x, r.spawn.y, 3 * 32 - 1)).to_be(0)
    -- every land cell is reachable from the spawn
    local cells = w.terrain:cells()
    local land = {}
    for i = 1, #cells do land[i] = cells[i] == 11 and 0 or 1 end
    local labels = moon.gen.regions(96, 96, land)
    local cx, cy = r.spawn.x // 32, r.spawn.y // 32
    local home = labels[cy * 96 + cx + 1]
    for i = 1, #cells do
      if land[i] == 1 then expect(labels[i]).to_be(home) end
    end
    -- trees only on forest ground
    for _, id in ipairs(w:props():rect(0, 0, 96 * 32, 96 * 32, moon.world.prop_ids().wg_tree)) do
      local p = w:prop(id)
      expect((w:terrain_at(p.x, p.y))).to_be("wg_forest")
    end
  end)
end)
