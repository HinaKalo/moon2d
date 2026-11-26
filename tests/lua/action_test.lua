-- moon.action (frame-data moves, buffer, graph) and moon.feel (timers)
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local A = moon.action

local anims = { quick = { durations = { 0.1, 0.1, 0.1, 0.1, 0.1 } }, slash = { durations = { 0.05, 0.05, 0.05, 0.05 } } }

local function make()
  return A.moveset({
    jab = { anim = "quick", hits = { { frame = 2, box = { 0, -10, 10, 10 }, damage = 3 } }, cancel = { hit = 3, whiff = 4 }, motion = { { 0, 1, 50 } }, tags = { "light" } },
    cut = { anim = "slash", speed = 2, hits = { { frame = 1, frames = 2, box = { 0, -10, 20, 10 } } }, cancel = { hit = 2 }, invuln = { 0, 1 } },
    dodge = { anim = "slash", tags = { "move" } },
  }, anims)
end

describe("action runner", function()
  it("advances frames from animation timing", function()
    local r = A.runner(make(), {})
    r:play("jab")
    expect(r.frame).to_be(0)
    expect(r:phase()).to_be("startup")
    r:update(0.25)
    expect(r.frame).to_be(2)
    expect(r:phase()).to_be("active")
    expect(#r:active_hits()).to_be(1)
    r:update(0.1)
    expect(r:phase()).to_be("recovery")
    expect(r:playing()).to_be(true)
    r:update(0.2)
    expect(r:playing()).to_be(false)
  end)
  it("speed scales timing and invuln/motion read frame ranges", function()
    local r = A.runner(make(), {})
    r:play("cut")                  -- 4 frames of 0.025 s
    expect(r:invulnerable()).to_be(true)
    r:update(0.03)
    expect(r.frame).to_be(1)
    r:update(0.03)
    expect(r:invulnerable()).to_be(false)
    r:play("jab")
    expect((r:motion())).to_be(50)
  end)
  it("cancel windows depend on connecting", function()
    local r = A.runner(make(), {})
    r:play("jab")
    r:update(0.31)                 -- frame 3
    expect(r:cancelable()).to_be(false)
    r:connect("hit")
    expect(r:cancelable()).to_be(true)
  end)
  it("registers one hit per target", function()
    local r = A.runner(make(), {})
    r:play("jab")
    local h = make().jab.hits[1]
    local target = {}
    expect(r:register(h, target)).to_be(true)
    expect(r:register(h, target)).to_be(false)
  end)
end)

describe("action buffer and graph", function()
  it("buffers presses for a window and pauses", function()
    local b = A.buffer({ attack = 3 })
    b:press("attack")
    for _ = 1, 3 do b:update() end
    expect(b:has("attack")).to_be(true)
    b.paused = true
    b:update(); b:update()
    expect(b:has("attack")).to_be(true)
    b.paused = false
    b:update()
    expect(b:has("attack")).to_be(false)
  end)
  it("picks edges by priority, cancel window and condition", function()
    local r = A.runner(make(), {})
    local b = A.buffer({ attack = 10, dodge = 10 })
    local ctx = { air = false }
    local g = A.graph({
      { input = "attack", from = "free", to = "jab" },
      { input = "attack", from = "jab", to = "cut", keep_chain = true },
      { input = "attack", from = "free", to = "cut", priority = 5, when = function(c) return c.air end },
      { input = "dodge", from = "*", to = "dodge", anytime = true, priority = 100 },
      { input = "attack", from = "tag:move", to = function(c) return c.air and "cut" or "jab" end },
    })
    b:press("attack")
    expect(g:step(r, b, ctx)).to_be("jab")
    b:press("attack")
    expect(g:step(r, b, ctx)).to_be_nil()     -- jab not cancelable yet
    r:update(0.31); r:connect("hit")
    expect(g:step(r, b, ctx)).to_be("cut")
    expect(r.chain).to_be(2)
    b:press("dodge")
    expect(g:step(r, b, ctx)).to_be("dodge")  -- anytime
    r:stop()
    ctx.air = true
    b:press("attack")
    expect(g:step(r, b, ctx)).to_be("cut")    -- higher priority conditional edge
  end)
end)

describe("feel", function()
  it("scoped hitstop and slow motion recover", function()
    local F = moon.feel
    F.reset()
    local a, b = {}, {}
    F.hitstop(2, a)
    expect(F.frozen(a)).to_be(true)
    expect(F.frozen(b)).to_be(false)
    F.thaw(a); F.thaw(a)
    expect(F.frozen(a)).to_be(false)
    F.slowmo(0.25, 0.1, 0.1)
    expect(F.dt(1)).to_be(0.25)
    for _ = 1, 20 do F.update(1 / 60) end
    expect(F.time_scale).to_be(1)
    F.popup("x", 0, 0)
    expect(#F.popups).to_be(1)
    for _ = 1, 60 do F.update(1 / 60) end
    expect(#F.popups).to_be(0)
  end)
end)
