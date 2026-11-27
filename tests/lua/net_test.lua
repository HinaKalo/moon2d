-- moon.net + moon.netplay in one process: loopback connections, simulated latency, a room host
-- and clients. Real time passes between ticks (the simulator delays by wall-clock milliseconds).
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local netplay = moon.netplay

local function wait_ms(ms)
  local until_t = moon.net.now() + ms / 1000
  while moon.net.now() < until_t do end
end

moon.world.prefab("np_hero", {
  speed = 60,
  apply_input = function(e, input, dt)
    e.x = e.x + (input.x or 0) * e.speed * dt
    e.y = e.y + (input.y or 0) * e.speed * dt
  end,
})

describe("moon.net loopback", function()
  it("delivers open, messages in order, and close", function()
    local a, b = moon.net.loopback()
    for i = 1, 5 do moon.net.send(a, { n = i, s = "x" }) end
    local got, opened = {}, 0
    for _, ev in ipairs(moon.net.poll()) do
      if ev.type == "open" then opened = opened + 1 end
      if ev.type == "message" and ev.conn == b then got[#got + 1] = ev.data.n end
    end
    expect(opened).to_be(2)
    expect(table.concat(got, ",")).to_be("1,2,3,4,5")
    expect(moon.net.stats(a).msgs_out).to_be(5)
    moon.net.close(a)
    local closed
    for _, ev in ipairs(moon.net.poll()) do if ev.type == "close" then closed = ev.conn end end
    expect(closed).to_be(b)
    -- both ends know: the connections are freed
    expect(moon.net.stats(a)).to_be(nil)
    expect(moon.net.stats(b)).to_be(nil)
  end)

  it("delays by the simulated latency and keeps order", function()
    moon.net.sim(nil, { latency = 30, jitter = 10 })
    local a = moon.net.loopback()
    moon.net.sim(nil, { latency = 0, jitter = 0 })
    wait_ms(60)
    moon.net.poll() -- the open events
    for i = 1, 3 do moon.net.send(a, i) end
    expect(#moon.net.poll()).to_be(0)
    wait_ms(60)
    local got = {}
    for _, ev in ipairs(moon.net.poll()) do if ev.type == "message" then got[#got + 1] = ev.data end end
    expect(table.concat(got, ",")).to_be("1,2,3")
  end)
end)

describe("netplay authoritative", function()
  it("mirrors the server world, predicts the local player and converges under latency", function()
    moon.net.sim(nil, { latency = 40, jitter = 10 })
    local host = netplay.host({
      mode = "authoritative", players = 2,
      spawn_player = function(room, p) return room.world:spawn("np_hero", { x = 20 * p.index, y = 50 }) end,
    })
    local sessions = {}
    for i = 1, 2 do
      local c, s = moon.net.loopback()
      host:accept(s)
      sessions[i] = netplay.session(c, { name = "p" .. i })
      sessions[i]:join({ mode = "quick" })
    end
    moon.net.sim(nil, { latency = 0, jitter = 0 })
    local dt = moon.sys.tick_dt()
    -- handshake: hello, welcome, join, joined (each way 40 ms)
    for _ = 1, 200 do
      netplay.pump()
      host:update(dt)
      if sessions[1].state == "joined" and sessions[2].state == "joined" then break end
      wait_ms(4)
    end
    expect(sessions[2].state).to_be("joined")
    for tick = 1, 190 do
      netplay.pump()
      host:update(dt)
      for i, s in ipairs(sessions) do
        s:send_input(tick <= 100 and { x = i == 1 and 1 or 0, y = i == 2 and 1 or 0 } or {})
        s:update(dt)
      end
      wait_ms(4)
    end
    local s1 = sessions[1]
    expect(s1.state).to_be("joined")
    expect(s1.world:count("np_hero")).to_be(2)
    local server_e = host.world:get(host.players[1].entity)
    local mine = s1.world:get(s1.you)
    expect(server_e.x > 100).to_be(true)
    expect(math.abs(mine.x - server_e.x) < 0.01).to_be(true)
    local other = s1.world:get(host.players[2].entity)
    expect(math.abs(other.y - host.world:get(host.players[2].entity).y) < 1).to_be(true)
  end)
end)

describe("netplay rollback", function()
  it("two clients predict, roll back and agree on the state", function()
    moon.world.prefab("rb_hero", {
      apply_input = function(e, input) e.x = e.x + (input.x or 0); e.y = e.y + (input.y or 0) end,
    })
    local function setup(w, players)
      for p = 1, players do w:spawn("rb_hero", { x = p * 10, y = 0, player = p }) end
    end
    local function step(w, inputs, dt)
      for _, e in ipairs(w.entities) do e:apply_input(inputs[e.player] or {}, dt) end
      w:update(dt)
    end
    moon.net.sim(nil, { latency = 25, jitter = 15 })
    local host = netplay.host({ mode = "rollback", players = 2 })
    local sessions = {}
    for i = 1, 2 do
      local c, s = moon.net.loopback()
      host:accept(s)
      local sess = netplay.session(c, { name = "r" .. i })
      sess:use_rollback({ setup = setup, step = step, delay = 2 })
      sess:join({ mode = "quick" })
      sessions[i] = sess
    end
    moon.net.sim(nil, { latency = 0, jitter = 0 })
    local dt = moon.sys.tick_dt()
    local desync = false
    for _, s in ipairs(sessions) do s.on.desync = function() desync = true end end
    for _ = 1, 420 do
      netplay.pump()
      host:update(dt)
      for i, s in ipairs(sessions) do
        if s.rollback then
          -- different patterns per player: remote predictions are often wrong
          local k = s.rollback.tick
          s:send_input({ x = (math.floor(k / (7 + i)) % 2 == 0) and 1 or -1, y = (k % (5 + i) == 0) and 1 or 0 })
          s:update(dt)
        end
      end
      wait_ms(3)
    end
    for _ = 1, 30 do
      netplay.pump()
      host:update(dt)
      wait_ms(3)
    end
    local r1, r2 = sessions[1].rollback, sessions[2].rollback
    expect(r1 ~= nil and r2 ~= nil).to_be(true)
    expect(r1.rollbacks > 0 or r2.rollbacks > 0).to_be(true)
    -- every hash both clients reported for the same tick matches
    local compared = 0
    for tick, h in pairs(r1.hashes) do
      if r2.hashes[tick] then
        expect(r2.hashes[tick]).to_be(h)
        compared = compared + 1
      end
    end
    expect(compared >= 3).to_be(true)
    expect(desync).to_be(false)
  end)
end)

describe("netplay room features", function()
  local function setup_room(def, n)
    local host = netplay.host(def)
    local sessions = {}
    for i = 1, n do
      local c, s = moon.net.loopback()
      host:accept(s)
      sessions[i] = netplay.session(c, { name = "f" .. i })
      sessions[i]:join({ mode = "quick" })
    end
    local dt = moon.sys.tick_dt()
    local function run(ticks, inputs)
      for _ = 1, ticks do
        netplay.pump()
        host:update(dt)
        for i, s in ipairs(sessions) do
          if s.state == "joined" then s:send_input(inputs and inputs[i] or {}) end
          s:update(dt)
        end
      end
    end
    run(10)
    return host, sessions, run
  end

  it("sends only entities inside the area of interest", function()
    moon.world.prefab("aoi_hero", {
      speed = 60,
      apply_input = function(e, input, dt) e.x = e.x + (input.x or 0) * e.speed * dt end,
    })
    moon.world.prefab("aoi_flag", { net_always = true })
    local host, s, run = setup_room({
      mode = "authoritative", players = 2, aoi = 50,
      spawn_player = function(room, p) return room.world:spawn("aoi_hero", { x = p.index == 1 and 0 or 200, y = 0 }) end,
      on_start = function(room) room.world:spawn("aoi_flag", { x = 1000, y = 1000 }) end,
    }, 2)
    expect(s[1].world:count("aoi_hero")).to_be(1)
    expect(s[1].world:count("aoi_flag")).to_be(1)
    -- player 1 walks right until player 2 is within 50 px
    run(170, { { x = 1 }, {} })
    expect(s[1].world:count("aoi_hero")).to_be(2)
    -- and back out of range again
    run(120, { { x = -1 }, {} })
    run(10)
    expect(s[1].world:count("aoi_hero")).to_be(1)
    local _ = host
  end)

  it("rewinds other entities to the tick a player saw", function()
    moon.world.prefab("lc_hero", {
      apply_input = function(e, input) e.x = e.x + (input.x or 0) end,
    })
    local host, s, run = setup_room({
      mode = "authoritative", players = 2,
      spawn_player = function(room, p) return room.world:spawn("lc_hero", { x = 100 * p.index, y = 0 }) end,
    }, 2)
    run(30, { {}, { x = 1 } })
    local p1, p2 = host.players[1], host.players[2]
    local target = host.world:get(p2.entity)
    local now_x = target.x
    expect(p1.view ~= nil).to_be(true)
    local seen_x = host:rewind(p1, function() return target.x end)
    -- player 1 sees player 2 interpolated ~0.1 s behind: further left than now
    expect(seen_x < now_x).to_be(true)
    expect(seen_x >= 200).to_be(true)
    expect(target.x).to_be(now_x)
  end)

  it("lets only the owner call an entity's rpc", function()
    local used = {}
    moon.world.prefab("rpc_hero", {
      rpc = { wave = function(e, room, p, args) used[#used + 1] = p.index .. ":" .. tostring(args.n) end },
      rpc_public = { poke = true },
    })
    moon.world.prefab("rpc_hero_open", {
      extends = "rpc_hero",
      rpc = { poke = function(e, room, p) used[#used + 1] = "poke" .. p.index end },
    })
    local host, s, run = setup_room({
      mode = "authoritative", players = 2,
      spawn_player = function(room, p) return room.world:spawn(p.index == 1 and "rpc_hero" or "rpc_hero_open", { x = 0, y = 0 }) end,
    }, 2)
    local refused = 0
    s[2].on.rpc_refused = function() refused = refused + 1 end
    local e1, e2 = host.players[1].entity, host.players[2].entity
    s[1]:rpc(e1, "wave", { n = 7 })       -- owner: allowed
    s[2]:rpc(e1, "wave", { n = 9 })       -- not the owner: refused
    s[1]:rpc(e2, "poke")                  -- public: allowed for anyone
    run(5)
    table.sort(used)
    expect(table.concat(used, ",")).to_be("1:7,poke1")
    expect(refused).to_be(1)
    -- prefab rpc tables are behaviour: not copied into entity data or snapshots
    expect(rawget(host.world:get(e1), "rpc")).to_be(nil)
  end)
end)
