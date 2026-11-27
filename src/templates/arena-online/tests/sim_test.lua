-- moon2d test: the simulation is deterministic (rollback depends on it) and a match can be won.
local t = moon.test
local sim = require("sim")

-- a scripted input for player p at tick k (both chase and slash at different rhythms)
local function scripted(p, k, world)
  local me, foe
  for _, d in ipairs(world:tagged("duelist")) do
    if d.player == p then me = d else foe = d end
  end
  local dx, dy = foe.x - me.x, foe.y - me.y
  return {
    x = dx > 4 and 1 or (dx < -4 and -1 or 0), y = dy > 4 and 1 or (dy < -4 and -1 or 0),
    slash = (k % (7 + p * 3) < 2) or nil, dash = (k % (61 + p * 17) == 0) or nil,
  }
end

t.describe("arena simulation", function()
  t.it("two runs with the same inputs hash the same", function()
    local a, b = moon.world.new(), moon.world.new()
    sim.setup(a, 2, 1)
    sim.setup(b, 2, 1)
    local dt = 1 / 60
    for k = 1, 600 do
      local ia = { scripted(1, k, a), scripted(2, k, a) }
      local ib = { scripted(1, k, b), scripted(2, k, b) }
      sim.step(a, ia, dt)
      sim.step(b, ib, dt)
    end
    t.expect(a:hash()).to_be(b:hash())
  end)

  t.it("restoring a snapshot and re-simulating gives the same state", function()
    local w = moon.world.new()
    sim.setup(w, 2, 3)
    local dt = 1 / 60
    for k = 1, 100 do sim.step(w, { scripted(1, k, w), scripted(2, k, w) }, dt) end
    local snap = w:snapshot()
    for k = 101, 200 do sim.step(w, { scripted(1, k, w), scripted(2, k, w) }, dt) end
    local h1 = w:hash()
    w:restore(snap)
    for k = 101, 200 do sim.step(w, { scripted(1, k, w), scripted(2, k, w) }, dt) end
    t.expect(w:hash()).to_be(h1)
  end)

  t.it("someone wins", function()
    local w = moon.world.new()
    sim.setup(w, 2, 5)
    local match = w:find("match")
    for k = 1, 60 * 120 do
      sim.step(w, { scripted(1, k, w), scripted(2, k, w) }, 1 / 60)
      if match.winner > 0 then break end
    end
    t.expect(match.winner > 0).to_be(true)
    t.expect((match.kos[match.winner] or 0)).to_be(sim.KOS_TO_WIN)
  end)
end)
