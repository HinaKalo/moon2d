-- moon.world: prefabs, components, queries, events, persistence; moon.level Lua levels
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local W = moon.world

W.component("hp", { now = 5, max = 5 })
W.component("tmp", { v = 1 }, { transient = true })
W.prefab("base_mob", {
  tags = { "mob" }, hp = true, speed = 10,
  grow = function(e) e.speed = e.speed + 1 end,
  on_hit = function(e, n) e.hp.now = e.hp.now - n end,
})
W.prefab("rat", { extends = "base_mob", tags = { "small" }, hp = { now = 2 }, color = "grey" })
W.prefab("box", { body = { w = 10, h = 10 }, vel = { x = 0, y = 0 } })
W.prefab("floor", { body = { w = 200, h = 10, kind = "solid" } })
W.prefab("counter", {
  update = function(e, dt) e.n = (e.n or 0) + 1 end,
  on_spawn = function(e) e.spawned = true end,
  on_destroy = function(e) e.world.destroyed = (e.world.destroyed or 0) + 1 end,
})

describe("world prefabs", function()
  it("copies defaults, merges components and inherits behavior", function()
    local w = W.new()
    local a = w:spawn("rat", { x = 3 })
    local b = w:spawn("rat")
    expect(a.hp.now).to_be(2)
    expect(a.hp.max).to_be(5)
    expect(a.speed).to_be(10)
    expect(a.x).to_be(3)
    expect(a:is("mob")).to_be(true)
    expect(a:is("small")).to_be(true)
    expect(a:is("boss")).to_be(false)
    a:grow()
    expect(a.speed).to_be(11)
    expect(b.speed).to_be(10)
    a.hp.now = 1
    expect(b.hp.now).to_be(2)
    expect(a.world).to_be(w)
  end)

  it("dispatches events to the prefab and to world listeners", function()
    local w = W.new()
    local seen = {}
    w:on("hit", function(e, n) seen[#seen + 1] = n end)
    local r = w:spawn("rat")
    r:emit("hit", 1)
    expect(r.hp.now).to_be(1)
    expect(seen[1]).to_be(1)
  end)
end)

describe("world lifecycle and queries", function()
  it("runs update, on_spawn, and removes killed entities at the end of the tick", function()
    local w = W.new()
    local c = w:spawn("counter")
    expect(c.spawned).to_be(true)
    w:update(1 / 60)
    w:update(1 / 60)
    expect(c.n).to_be(2)
    c:kill()
    expect(w:count()).to_be(0) -- outside update: removed at once
    expect(w.destroyed).to_be(1)
    expect(c:alive()).to_be(false)
  end)

  it("keeps cached queries and tag lists in sync", function()
    local w = W.new()
    local r1 = w:spawn("rat")
    local r2 = w:spawn("rat")
    w:spawn("counter")
    expect(#w:query("hp")).to_be(2)
    expect(#w:tagged("small")).to_be(2)
    r1:remove("hp")
    expect(#w:query("hp")).to_be(1)
    r1:add("hp", { now = 9 })
    expect(r1.hp.max).to_be(5)
    expect(#w:query("hp")).to_be(2)
    r2:kill()
    expect(#w:tagged("small")).to_be(1)
    expect(w:find("counter").prefab).to_be("counter")
    expect(#w:near(0, 0, 1)).to_be(2)
  end)

  it("damage fires on_damage/on_death and kills at zero", function()
    W.prefab("frail", { health = { hp = 2, max = 2 }, on_death = function(e) e.world.deaths = (e.world.deaths or 0) + 1 end })
    local w = W.new()
    local f = w:spawn("frail")
    f:damage(1)
    expect(f.health.hp).to_be(1)
    f:damage(5)
    expect(f:alive()).to_be(false)
    expect(w.deaths).to_be(1)
  end)
end)

describe("world physics", function()
  it("moves bodies with collision and gravity", function()
    local w = W.new({ gravity = 600 })
    w:spawn("floor", { x = 100, y = 60 })
    local b = w:spawn("box", { x = 20, y = 0 })
    for _ = 1, 120 do w:update(1 / 60) end
    expect(b.y).to_be_near(50, 0.01) -- resting on the floor's top (feet anchor)
    expect(b.vel.y).to_be(0)
    expect(b:grounded()).to_be(true)
  end)
end)

describe("world persistence", function()
  it("save/load round-trips data and restores behavior; transient components are not saved", function()
    local w = W.new()
    local r = w:spawn("rat", { x = 7, tmp = { v = 3 } })
    r._cache = "runtime"
    w:spawn("counter")
    local data = w:save()
    local w2 = W.new()
    w2:load(moon.pack.decode(moon.pack.encode(data)))
    local r2 = w2:get(r.id)
    expect(r2.x).to_be(7)
    expect(r2.tmp).to_be_nil()
    expect(r2._cache).to_be_nil()
    r2:grow()
    expect(r2.speed).to_be(11)
    expect(w2:spawn("rat").id > r.id).to_be(true)
  end)

  it("snapshot/restore brings back the exact state and hash", function()
    local w = W.new({ gravity = 300 })
    w:spawn("floor", { x = 100, y = 80 })
    for i = 1, 5 do w:spawn("box", { x = i * 12, y = 0 }) end
    for _ = 1, 10 do w:update(1 / 60) end
    local snap, h = w:snapshot(), w:hash()
    for _ = 1, 30 do w:update(1 / 60) end
    expect(w:hash() == h).to_be(false)
    w:restore(snap)
    expect(w:hash()).to_be(h)
    -- the same steps from the restored state give the same result as the first time
    for _ = 1, 30 do w:update(1 / 60) end
    local h2 = w:hash()
    w:restore(snap)
    for _ = 1, 30 do w:update(1 / 60) end
    expect(w:hash()).to_be(h2)
  end)
end)

describe("level from a Lua table", function()
  it("spawns legend prefabs and builds collision", function()
    W.prefab("hero", { body = { w = 8, h = 8 }, vel = { x = 0, y = 0 } })
    local w = W.new({ gravity = 500 })
    local lv = moon.level.load(w, {
      tile = 16,
      legend = { ["#"] = "wall", H = "hero" },
      map = { "#####", "# H #", "#####" },
    })
    expect(lv.width).to_be(80)
    expect(lv.height).to_be(48)
    local h = w:find("hero")
    expect(h.x).to_be(40)
    expect(h.y).to_be(32)
    for _ = 1, 30 do w:update(1 / 60) end
    expect(h.y).to_be_near(32, 0.01)
    expect(lv:cell(5, 5)).to_be(1)
    expect(lv:cell(40, 20)).to_be(0)
  end)
end)

describe("path grid blockers", function()
  it("blocks cells on top of the static costs without touching them", function()
    local g = moon.path.grid(5, 1)
    expect(#g:find(0, 0, 4, 0)).to_be(4)
    g:block(2, 0)
    expect(g:blocked(2, 0)).to_be(true)
    expect(g:get(2, 0)).to_be(1)
    expect(g:find(0, 0, 4, 0)).to_be_nil()
    expect(g:passable(2, 0)).to_be(false)
    local f = g:flow({ { x = 4, y = 0 } })
    expect(f:dist(0, 0)).to_be_nil()
    g:clear_blocks()
    expect(#g:find(0, 0, 4, 0)).to_be(4)
    expect(f:dist(0, 0)).to_be_nil() -- a flow field keeps the costs it was built with
  end)
end)

describe("dialogue save and field hooks", function()
  it("resumes at the same line and runs presentation handlers", function()
    local shown = {}
    local graph = {
      start = { text = "one", bg = "forest", next = "two" },
      two = { text = "two", bg = "cave", actions = { { "call", "count" } }, next = nil },
    }
    local calls = 0
    local d = moon.dialogue.new(graph, { fields = { bg = function(v) shown[#shown + 1] = v end }, hooks = { count = function() calls = calls + 1 end } })
    d:start()
    d:advance()
    expect(d:line().text).to_be("two")
    expect(calls).to_be(1)
    local data = moon.pack.decode(moon.pack.encode(d:save()))
    local d2 = moon.dialogue.new(graph, { fields = { bg = function(v) shown[#shown + 1] = "again:" .. v end }, hooks = { count = function() calls = calls + 1 end } })
    d2:load(data)
    expect(d2:line().text).to_be("two")
    expect(calls).to_be(1)
    expect(shown[1]).to_be("forest")
    expect(shown[2]).to_be("cave")
    expect(shown[3]).to_be("again:cave")
  end)
end)
