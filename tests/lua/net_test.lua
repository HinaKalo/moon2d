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

describe("moon.net websocket", function()
  local port = 47613

  -- bytes that do not compress (a fixed linear congruential sequence)
  local function noise(n, seed)
    local out, x = {}, seed
    for i = 1, n do
      x = (x * 1103515245 + 12345) % 2147483648
      out[i] = string.char((x >> 16) & 255)
    end
    return table.concat(out)
  end

  -- poll until done(events) is true or `secs` pass; returns the events seen
  local function collect(secs, done)
    local evs, until_t = {}, moon.net.now() + secs
    while moon.net.now() < until_t do
      for _, ev in ipairs(moon.net.poll()) do evs[#evs + 1] = ev end
      if done(evs) then break end
    end
    return evs
  end

  local function of(evs, kind, conn)
    local list = {}
    for _, ev in ipairs(evs) do
      if ev.type == kind and ev.conn == conn then list[#list + 1] = ev end
    end
    return list
  end

  it("carries big messages, deflates them when both ends agree, and drops oversized ones", function()
    local ok = moon.net.listen(port, { host = "127.0.0.1" })
    if not ok then return end -- the port is taken on this machine: nothing to check here
    local client = moon.net.connect(("ws://127.0.0.1:%d/ws"):format(port))
    local server
    collect(5, function(evs)
      for _, ev in ipairs(evs) do
        if ev.type == "open" and ev.conn ~= client then server = ev.conn end
      end
      return server ~= nil and #of(evs, "open", client) > 0
    end)
    expect(server ~= nil).to_be(true)
    expect(moon.net.transport(client)).to_be("ws")
    expect(moon.net.owner(server)).to_be(0)

    moon.net.configure(client, { compress = true })
    moon.net.configure(server, { compress = true })
    local world = {}
    for i = 1, 400 do world[i] = { id = i, kind = "tree", x = i * 16, y = (i * 7) % 300, hp = 100 } end
    local blob = noise(600 * 1024, 7) -- bigger than the old 256 KB limit, does not compress
    moon.net.send(server, world)
    moon.net.send(client, { blob = blob })
    moon.net.send(client, { t = "small" })
    local evs = collect(10, function(e) return #of(e, "message", client) >= 1 and #of(e, "message", server) >= 2 end)
    local to_client, to_server = of(evs, "message", client), of(evs, "message", server)
    expect(#to_client).to_be(1)
    expect(to_client[1].data).to_equal(world)
    expect(#to_server).to_be(2)
    expect(to_server[1].data.blob == blob).to_be(true)
    expect(to_server[2].data.t).to_be("small")

    local s, cl = moon.net.stats(server), moon.net.stats(client)
    -- the world went out deflated, the noise as it was
    expect(s.wire_out < s.bytes_out / 3).to_be(true)
    expect(cl.wire_in).to_be(s.wire_out)
    expect(cl.bytes_in).to_be(s.bytes_out)
    expect(cl.wire_out).to_be(cl.bytes_out)

    -- the server lowers this peer's limit: a bigger message ends the connection
    moon.net.configure(server, { max_message = 2048 })
    moon.net.send(client, noise(4096, 3))
    evs = collect(5, function(e) return #of(e, "close", server) > 0 and #of(e, "close", client) > 0 end)
    expect(#of(evs, "close", server)).to_be(1)
    expect(of(evs, "close", server)[1].reason).to_be("message too large")
    expect(#of(evs, "close", client)).to_be(1)
  end)
end)

describe("netplay seats", function()
  moon.world.prefab("seat_hero", {
    apply_input = function(e, input) e.x = e.x + (input.x or 0) end,
  })

  -- a room taking loopback connections; add() joins a new client (opts: token, device)
  local function room(def)
    moon.net.sim(nil, { latency = 0, jitter = 0, loss = 0 }) -- earlier tests leave latency on
    def.mode = def.mode or "authoritative"
    def.spawn_player = def.spawn_player or function(r, p) return r.world:spawn("seat_hero", { x = 10 * p.index, y = 0 }) end
    local host = netplay.host(def)
    local sessions = {}
    local events = {}
    local function add(opts)
      opts = opts or {}
      local c, s = moon.net.loopback()
      host:accept(s)
      local sess = netplay.session(c, { name = opts.name, token = opts.token })
      sess.device = opts.device
      local log = {}
      events[sess] = log
      for _, name in ipairs({ "away", "rejoined", "left", "kicked", "joined" }) do
        sess.on[name] = function(_, a, b) log[#log + 1] = name .. ":" .. tostring(a) .. (b and (":" .. tostring(b)) or "") end
      end
      sess:join({ mode = "quick" })
      sessions[#sessions + 1] = sess
      return sess
    end
    local dt = moon.sys.tick_dt()
    local function run(ticks)
      for _ = 1, ticks do
        netplay.pump()
        host:update(dt)
        for _, s in ipairs(sessions) do
          if s.state == "joined" then s:send_input({}) end
          s:update(dt)
        end
      end
    end
    return host, add, run, events
  end

  local function has(log, item)
    for _, v in ipairs(log) do if v == item then return true end end
    return false
  end

  it("holds a dropped player's seat and entity, and gives them back with the token", function()
    local host, add, run, events = room({ players = 2, seat_grace = 5 })
    local a, b = add({ name = "a" }), add({ name = "b" })
    run(5)
    expect(a.state).to_be("joined")
    local seat = host.players[a.index]
    local hero = seat.entity
    moon.net.close(a.conn) -- the connection drops, no goodbye
    run(3)
    expect(seat.state).to_be("away")
    expect(host:count()).to_be(1)
    expect(host:taken()).to_be(2)
    expect(host:full()).to_be(true)
    expect(has(events[b], "away:" .. a.index)).to_be(true)
    expect(host.world:get(hero) ~= nil).to_be(true)
    -- the room is full while the seat is held
    local c = add({ name = "c" })
    run(5)
    expect(c.state).to_be("rejected")
    -- back with the token: same seat, same entity
    local a2 = add({ name = "a", token = a.token })
    run(8) -- hello, welcome, join, joined, then a full snapshot
    expect(a2.state).to_be("joined")
    expect(a2.index).to_be(a.index)
    expect(a2.resumed).to_be(true)
    expect(host.players[a.index]).to_be(seat)
    expect(seat.state).to_be("online")
    expect(seat.entity).to_be(hero)
    expect(a2.you).to_be(hero)
    expect(has(events[b], "rejoined:" .. a.index)).to_be(true)
  end)

  it("releases a seat after the grace period, and at once on bye", function()
    local released = {}
    local host, add, run, events = room({
      players = 3, seat_grace = 0.25,
      on_release = function(_, p, reason) released[#released + 1] = p.index .. ":" .. reason end,
    })
    local a, b, c = add(), add(), add()
    run(5)
    local hero_a, hero_c = host.players[a.index].entity, host.players[c.index].entity
    moon.net.close(a.conn)
    run(math.ceil(0.3 / moon.sys.tick_dt()) + 2)
    expect(host.players[a.index]).to_be(nil)
    expect(host.world:get(hero_a)).to_be(nil)
    expect(has(events[b], "left:" .. a.index .. ":timeout")).to_be(true)
    -- a player who says goodbye frees the seat now
    c:close()
    run(2)
    expect(host.players[c.index]).to_be(nil)
    expect(host.world:get(hero_c)).to_be(nil)
    expect(has(events[b], "left:" .. c.index .. ":bye")).to_be(true)
    expect(table.concat(released, ",")).to_be(a.index .. ":timeout," .. c.index .. ":bye")
    expect(host:taken()).to_be(1)
    -- the freed seats are open again
    local d = add()
    run(5)
    expect(d.state).to_be("joined")
    expect(d.index).to_be(a.index)
  end)

  it("hands a seat to the same player's new connection and kicks the old one", function()
    local host, add, run, events = room({ players = 2 })
    local a = add({ name = "a" })
    run(5)
    local seat = host.players[a.index]
    local a2 = add({ name = "a", token = a.token })
    run(5)
    expect(a.state).to_be("kicked")
    expect(a.reason).to_be("replaced")
    expect(has(events[a], "kicked:replaced")).to_be(true)
    expect(a2.state).to_be("joined")
    expect(host.players[a.index]).to_be(seat)
    expect(seat.conn ~= nil and host.by_conn[seat.conn]).to_be(seat)
    expect(host:count()).to_be(1)
  end)

  it("brings a player back to a held seat by device identity", function()
    local host, add, run = room({ players = 2, seat_grace = 10 })
    local dev = "device-key-0123456789abcdef"
    local a = add({ name = "a", device = dev })
    local b = add({ name = "b", device = "another-device-key-000000" })
    run(5)
    local seat = host.players[a.index]
    expect(seat.identity ~= nil).to_be(true)
    expect(seat.identity:sub(1, 2)).to_be("d:")
    expect(seat.identity:find(dev, 1, true)).to_be(nil) -- only a hash of the key is kept
    moon.net.close(a.conn)
    run(3)
    -- no token (the game restarted), same device: the held seat
    local a2 = add({ name = "a", device = dev })
    run(5)
    expect(a2.state).to_be("joined")
    expect(a2.index).to_be(a.index)
    expect(host.players[a.index]).to_be(seat)
    -- a live seat is not taken over by identity alone (a second window of the same install)
    local a3 = add({ name = "a", device = dev })
    run(5)
    expect(a3.state).to_be("rejected")
    expect(a2.state).to_be("joined")
    local _ = b
  end)
end)

describe("netplay persistent rooms", function()
  local log = {}
  moon.world.prefab("pr_hero", {
    apply_input = function(e, input) e.x = e.x + (input.x or 0) end,
    on_destroy = function(e) log[#log + 1] = "destroy" .. e.id end,
    on_vanish = function(e, why) log[#log + 1] = "vanish:" .. why end,
  })
  moon.world.prefab("pr_tree", {})

  local function def(extra)
    local d = {
      mode = "authoritative", players = 2, persist = { autosave = 0, async = false },
      spawn_player = function(r, p) return r.world:spawn("pr_hero", { x = 5, y = 0 }) end,
      on_new_world = function(r, seed)
        r.state.seed_seen = seed
        for i = 1, 3 do r.world:spawn("pr_tree", { x = i * 10, y = 0 }) end
      end,
    }
    for k, v in pairs(extra or {}) do d[k] = v end
    return d
  end

  -- join a loopback client with a device key and run until it is in
  local function join(host, device, sessions)
    local c, s = moon.net.loopback()
    host:accept(s)
    local sess = netplay.session(c, { name = "p" })
    sess.device = device
    sess:join({ mode = "quick" })
    sessions[#sessions + 1] = sess
    return sess
  end

  local function run(host, sessions, ticks, input)
    local dt = moon.sys.tick_dt()
    for _ = 1, ticks do
      netplay.pump()
      host:update(dt)
      for _, s in ipairs(sessions) do
        if s.state == "joined" then s:send_input(input or {}) end
        s:update(dt)
      end
    end
  end

  it("saves the world, state and a departed player's character, and loads them back", function()
    moon.net.sim(nil, { latency = 0, jitter = 0, loss = 0 })
    local sessions = {}
    local h1 = netplay.host(def(), { world = "ptest_a", new = true, seed = 99 })
    expect(h1.state.seed_seen).to_be(99)
    expect(h1.world:count("pr_tree")).to_be(3)
    local a = join(h1, "persist-device-aaaaaaaaaaaa", sessions)
    run(h1, sessions, 10)
    run(h1, sessions, 7, { x = 1 })
    run(h1, sessions, 5)
    local seat = h1.players[a.index]
    local hero = h1.world:get(seat.entity)
    local x = hero.x
    expect(x > 5).to_be(true)
    h1.state.score = 42
    a:close() -- bye: the seat is released, the character goes into the record
    run(h1, sessions, 3)
    expect(h1.world:count("pr_hero")).to_be(0)
    expect(log[#log]).to_be("vanish:logout") -- stashed, not destroyed
    expect(h1.records[seat.identity].entity.x).to_be(x)
    local hash = h1:save(true)

    local h2 = netplay.host(def(), { world = "ptest_a" })
    expect(h2.loaded_hash).to_be(hash)
    expect(h2.seed).to_be(99)
    expect(h2.state.score).to_be(42)
    expect(h2.world:count("pr_tree")).to_be(3)
    expect(h2.world:count("pr_hero")).to_be(0)
    -- the same player comes back: their character, where they left it
    local sessions2 = {}
    local b = join(h2, "persist-device-aaaaaaaaaaaa", sessions2)
    run(h2, sessions2, 10)
    expect(b.state).to_be("joined")
    local back = h2.world:get(h2.players[b.index].entity)
    expect(back.prefab).to_be("pr_hero")
    expect(back.x).to_be(x)
    expect(h2.records[h2.players[b.index].identity].entity).to_be(nil)
    -- someone else gets a new character
    local c = join(h2, "persist-device-bbbbbbbbbbbb", sessions2)
    run(h2, sessions2, 10)
    expect(h2.world:get(h2.players[c.index].entity).x).to_be(5)
  end)

  it("keeps an online player's character in their record, not in the world", function()
    local sessions = {}
    local h1 = netplay.host(def(), { world = "ptest_b", new = true })
    local a = join(h1, "persist-device-cccccccccccc", sessions)
    run(h1, sessions, 10)
    run(h1, sessions, 4, { x = 1 })
    run(h1, sessions, 4)
    local x = h1.world:get(h1.players[a.index].entity).x
    h1:save(true) -- e.g. the server stops while they play
    local h2 = netplay.host(def(), { world = "ptest_b" })
    expect(h2.world:count("pr_hero")).to_be(0)
    local sessions2 = {}
    local b = join(h2, "persist-device-cccccccccccc", sessions2)
    run(h2, sessions2, 10)
    expect(h2.world:get(h2.players[b.index].entity).x).to_be(x)
  end)

  it("refuses a save whose content does not match its hash, and starts afresh on request", function()
    local h1 = netplay.host(def(), { world = "ptest_c", new = true })
    local payload = h1:save_payload()
    payload.body.state.cheat = true -- changed after the hash was taken
    moon.fs.write_save(h1:save_path(), moon.pack.deflate(moon.pack.encode(payload)))
    expect(function() netplay.host(def(), { world = "ptest_c" }) end).to_throw("verification")
    local h2 = netplay.host(def(), { world = "ptest_c", new = true })
    expect(h2.state.cheat).to_be(nil)
    expect(h2.world:count("pr_tree")).to_be(3)
  end)

  it("pauses an empty world and saves when the last player leaves", function()
    local saved = 0
    local sessions = {}
    local h = netplay.host(def({ persist = { autosave = 0.1, async = false } }), { world = "ptest_d", new = true })
    h.on_saved = function() saved = saved + 1 end
    local t0 = h.world.tick
    run(h, sessions, 20)
    expect(h.world.tick).to_be(t0) -- nobody online: the world does not run
    expect(saved).to_be(0)
    local a = join(h, "persist-device-dddddddddddd", sessions)
    run(h, sessions, 30)
    expect(h.world.tick > t0).to_be(true)
    expect(saved >= 2).to_be(true) -- autosaves every 0.1 s while someone plays
    local before = saved
    moon.net.close(a.conn) -- drops (seat held): the room is empty now
    run(h, sessions, 3)
    expect(saved).to_be(before + 1)
  end)
end)
