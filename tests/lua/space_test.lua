-- moon.space and chunked worlds: spatial queries, sleeping, wake-up catch-up, persistence
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local W = moon.world

W.prefab("sp_hero", { anchor = true, update = function(e, dt) e.ticks = (e.ticks or 0) + 1 end })
W.prefab("sp_crop", {
  tags = { "plant" },
  update = function(e, dt) e.grown = (e.grown or 0) + dt end,
  on_sleep = function(e) e.sleeps = (e.sleeps or 0) + 1 end,
  on_wake = function(e, secs) e.grown = (e.grown or 0) + secs end,
})
W.prefab("sp_beacon", { always_active = true, update = function(e) e.ticks = (e.ticks or 0) + 1 end })
W.prefab("sp_dot", { shape = { w = 2, h = 2 } })

describe("moon.space", function()
  it("answers rectangle and circle queries in a stable order", function()
    local s = moon.space.new({ cell = 32, chunk = 256 })
    local es = {}
    for i = 1, 50 do
      es[i] = { id = i, x = (i % 10) * 20, y = math.floor(i / 10) * 20 }
      s:add(es[i])
    end
    local out = {}
    local n = s:rect(0, 0, 41, 21, out)
    expect(n).to_be(5)
    for i = 2, n do expect(out[i].id > out[i - 1].id).to_be(true) end
    n = s:circle(100, 40, 25, out)
    expect(out[1].x).to_be(100)
    expect(out[1].y).to_be(40)
    expect(out[n + 1]).to_be_nil()
    es[1].x = 5000
    s:update(es[1])
    local x = s:pos(1)
    expect(x).to_be(5000)
    expect(s:remove(1)).to_be(true)
    expect(s:has(1)).to_be(false)
    expect(s:count()).to_be(49)
  end)

  it("syncs many positions in one call", function()
    local s = moon.space.new()
    local list = {}
    for i = 1, 10 do list[i] = { id = i, x = 0, y = 0 }; s:add(list[i]) end
    for i = 1, 10 do list[i].x = i * 1000 end
    s:sync(list)
    local out = {}
    expect(s:rect(4999, -1, 2, 2, out)).to_be(1)
    expect(out[1].id).to_be(5)
  end)
end)

describe("chunked worlds", function()
  it("only updates entities near an anchor and catches up on wake", function()
    local w = W.new({ chunk = 100, active_radius = 1 })
    local hero = w:spawn("sp_hero", { x = 50, y = 50 })
    local near = w:spawn("sp_crop", { x = 120, y = 50 })
    local far = w:spawn("sp_crop", { x = 2000, y = 50 })
    local beacon = w:spawn("sp_beacon", { x = 9000, y = 9000 })
    local dt = 1 / 60
    for _ = 1, 60 do w:update(dt) end
    expect(hero.ticks).to_be(60)
    expect(near.grown).to_be_near(1, 1e-9)
    expect(far.grown).to_be_nil()
    expect(far:sleeping()).to_be(true)
    expect(far.sleeps).to_be(1)
    expect(beacon.ticks).to_be(60)
    -- walk the hero over: the far crop wakes and gets the time it slept
    hero:set_pos(1950, 50)
    w:update(dt)
    expect(far:sleeping()).to_be(false)
    expect(far.grown).to_be_near(61 * dt, 1e-9)
    expect(near:sleeping()).to_be(true)
  end)

  it("keeps everything awake without anchors", function()
    local w = W.new({ chunk = 100 })
    local a = w:spawn("sp_crop", { x = 0, y = 0 })
    local b = w:spawn("sp_crop", { x = 99999, y = 0 })
    w:update(0.5)
    expect(a.grown).to_be(0.5)
    expect(b.grown).to_be(0.5)
  end)

  it("uses the index for near and in_rect", function()
    local w = W.new({ chunk = 256 })
    for i = 1, 100 do w:spawn("sp_crop", { x = i * 10, y = 0 }) end
    local near = w:near(500, 0, 25, "plant")
    expect(#near).to_be(5)
    expect(near[1].x).to_be(500)
    local r = w:in_rect(0, -1, 100, 2)
    expect(#r).to_be(9)
    -- killed entities leave the index
    near[1]:kill()
    expect(#w:near(500, 0, 1)).to_be(0)
  end)

  it("saves and restores sleep state deterministically", function()
    local w = W.new({ chunk = 100, active_radius = 0 })
    w:spawn("sp_hero", { x = 10, y = 10 })
    w:spawn("sp_crop", { x = 500, y = 10 })
    w:update(1 / 60)
    local h1 = w:hash()
    local snap = w:snapshot()
    local data = w:save()
    w:update(1 / 60)
    w:restore(snap)
    expect(w:hash()).to_be(h1)
    local w2 = W.new({ chunk = 100, active_radius = 0 })
    w2:load(data)
    expect(w2:hash()).to_be(w:hash())
    w:update(1 / 60)
    w2:update(1 / 60)
    expect(w2:hash()).to_be(w:hash())
  end)

  it("culls drawing to the view", function()
    local w = W.new({ chunk = 256 })
    for i = 0, 99 do w:spawn("sp_dot", { x = i * 100, y = 0 }) end
    w.view = { x = 0, y = -50, w = 300, h = 100 }
    w.draw_margin = 0
    w:draw()
    expect(w.drawn).to_be(3)
    w.view = nil
    w:draw()
    expect(w.drawn).to_be(100)
  end)
end)
