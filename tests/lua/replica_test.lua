-- moon.replica: native snapshot encoding (each field encoded once per frame, per-client baselines,
-- area of interest, byte budget, sleeping entities) and its use by moon.netplay.
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local decode = moon.pack.decode
local F = { "x", "y", "hp", "state" }

local function ent(id, x, y, extra)
  local e = { id = id, prefab = "thing", x = x or 0, y = y or 0, hp = 10 }
  for k, v in pairs(extra or {}) do e[k] = v end
  return e
end

-- one send frame over a list of entities (opts[e] = { always, priority })
local function frame(rep, list, opts)
  rep:frame()
  for _, e in ipairs(list) do
    local o = opts and opts[e] or {}
    rep:put(e, F, o.always, o.priority)
  end
  rep:finish()
end

local function snap(view, header, force)
  local bytes = view:snapshot(header, force)
  return bytes and decode(bytes)
end

local function count(t)
  local n = 0
  for _ in pairs(t or {}) do n = n + 1 end
  return n
end

describe("moon.replica", function()
  it("sends everything first, then only the fields that changed", function()
    local rep = moon.replica.new()
    local a, b = ent(1, 5, 6), ent(2, 7, 8, { state = "idle" })
    frame(rep, { a, b })
    local v = rep:view()
    local s = snap(v, { t = "snap", tick = 4 })
    expect(s.t).to_be("snap")
    expect(s.tick).to_be(4)
    expect(s.full).to_be(true)
    expect(s.ents[1].prefab).to_be("thing")
    expect(s.ents[1].x).to_be(5)
    expect(s.ents[1].state).to_be_nil()
    expect(s.ents[2].state).to_be("idle")
    -- nothing changed: nothing to send (unless forced)
    frame(rep, { a, b })
    expect(v:snapshot({ t = "snap" })).to_be_nil()
    expect(snap(v, { t = "snap" }, true).ents).to_be_nil()
    a.hp = 9
    frame(rep, { a, b })
    s = snap(v)
    expect(count(s.ents)).to_be(1)
    expect(s.ents[1].hp).to_be(9)
    expect(s.ents[1].x).to_be_nil()
    expect(s.ents[1].prefab).to_be_nil()
    expect(s.full).to_be_nil()
    expect(v:knows(1)).to_be(true)
  end)

  it("encodes once: every view gets the same bytes for the same changes", function()
    local rep = moon.replica.new()
    local list = {}
    for i = 1, 20 do list[i] = ent(i, i * 3, 0, { tags = { "a", "b" }, inv = { wood = i } }) end
    frame(rep, list)
    local v1, v2 = rep:view(), rep:view()
    expect(v1:snapshot()).to_be(v2:snapshot())
    list[7].x = 99
    frame(rep, list)
    local b1, b2 = v1:snapshot({ t = "snap" }), v2:snapshot({ t = "snap" })
    expect(b1).to_be(b2)
    expect(decode(b1).ents[7].x).to_be(99)
    local st = rep:stats()
    expect(st.entities).to_be(20)
    expect(st.reads).to_be(80)
  end)

  it("lists fields that became nil, and skips values that cannot travel", function()
    local rep = moon.replica.new()
    local a = ent(1, 0, 0, { state = "angry" })
    frame(rep, { a })
    local v = rep:view()
    snap(v)
    a.state = nil
    frame(rep, { a })
    local s = snap(v)
    expect(s.ents[1]._nil[1]).to_be("state")
    a.state = function() end
    frame(rep, { a })
    expect(v:snapshot()).to_be_nil()
    -- a client that joins now gets the entity without the field, and is told it is nil
    local late = snap(rep:view())
    expect(late.ents[1].state).to_be_nil()
    expect(late.ents[1]._nil[1]).to_be("state")
  end)

  it("tells destroyed entities from vanished ones and ones out of view", function()
    local rep = moon.replica.new()
    local a, b, c = ent(1, 0, 0), ent(2, 10, 0), ent(3, 20, 0)
    frame(rep, { a, b, c })
    local v = rep:view()
    snap(v)
    rep:vanish(2)
    frame(rep, { c })
    local s = snap(v)
    expect(s.gone[1]).to_be(1)
    expect(#s.gone).to_be(1)
    expect(s.out[1]).to_be(2)
    expect(v:knows(1)).to_be(false)
    -- the same id coming back (an unstashed player) arrives in full
    frame(rep, { b, c })
    s = snap(v)
    expect(s.ents[2].prefab).to_be("thing")
    expect(v:knows(2)).to_be(true)
  end)

  it("keeps known entities a margin beyond the edge of the area of interest", function()
    local rep = moon.replica.new()
    local me, other = ent(1, 0, 0), ent(2, 120, 0)
    local flag = ent(3, 5000, 5000)
    local opts = { [flag] = { always = true } }
    frame(rep, { me, other, flag }, opts)
    local v = rep:view()
    v:own(1)
    v:focus(0, 0, 100, 25)
    local s = snap(v)
    expect(s.ents[1] ~= nil).to_be(true)
    expect(s.ents[2]).to_be_nil()
    expect(s.ents[3] ~= nil).to_be(true) -- always
    other.x = 90
    frame(rep, { me, other, flag }, opts)
    expect(snap(v).ents[2].x).to_be(90)
    -- 110 is past the edge but inside the margin: still known, still updated
    other.x = 110
    frame(rep, { me, other, flag }, opts)
    s = snap(v)
    expect(s.ents[2].x).to_be(110)
    expect(s.out).to_be_nil()
    other.x = 130
    frame(rep, { me, other, flag }, opts)
    s = snap(v)
    expect(s.out[1]).to_be(2)
    expect(v:knows(2)).to_be(false)
    -- a rectangle
    v:area(100, -10, 200, 10)
    frame(rep, { me, other, flag }, opts)
    s = snap(v)
    expect(s.ents[2].prefab).to_be("thing")
    expect(v:knows(1)).to_be(true) -- the own entity is always in view
  end)

  it("sends the own entity first under a byte budget and lets the rest catch up", function()
    local rep = moon.replica.new()
    local list = {}
    for i = 1, 40 do list[i] = ent(i, i, 0, { name = ("entity number %d"):format(i) }) end
    frame(rep, list)
    local v = rep:view({ budget = 200 })
    v:own(40)
    local s = snap(v)
    expect(s.ents[40] ~= nil).to_be(true)
    local first = count(s.ents)
    expect(first < 40).to_be(true)
    expect(v:stats().pending).to_be(40 - first)
    local got = {}
    for id in pairs(s.ents) do got[id] = true end
    for _ = 1, 40 do
      frame(rep, list)
      s = snap(v)
      for id in pairs(s and s.ents or {}) do got[id] = true end
    end
    expect(count(got)).to_be(40)
    expect(v:stats().known).to_be(40)
    -- an entity that keeps changing does not starve the others
    v:set_budget(12)
    v:own()
    for i = 1, 40 do list[i].hp = 1 end
    local seen = {}
    for _ = 1, 40 do
      list[40].x = list[40].x + 1
      frame(rep, list)
      s = snap(v)
      for id in pairs(s and s.ents or {}) do seen[id] = true end
    end
    expect(count(seen)).to_be(40)
  end)

  it("resends until acknowledged on an acked view", function()
    local rep = moon.replica.new()
    local a, b = ent(1, 0, 0), ent(2, 0, 0)
    frame(rep, { a, b })
    local v = rep:view({ acked = true })
    local s1 = snap(v)
    expect(s1.seq).to_be(1)
    expect(s1.ents[1].prefab).to_be("thing")
    -- not acknowledged: the next snapshot carries the entities in full again
    frame(rep, { a, b })
    local s2 = snap(v)
    expect(s2.ents[1].prefab).to_be("thing")
    expect(v:knows(1)).to_be(false)
    expect(v:ack(s2.seq)).to_be(true)
    expect(v:ack(s2.seq)).to_be(false)
    expect(v:knows(1)).to_be(true)
    frame(rep, { a, b })
    expect(v:snapshot()).to_be_nil()
    -- a change is repeated until a snapshot holding it is acknowledged (s1, older, changes nothing)
    a.x = 5
    frame(rep, { a, b })
    local s4 = snap(v)
    expect(s4.ents[1].x).to_be(5)
    expect(s4.ents[1].prefab).to_be_nil()
    frame(rep, { a, b })
    local s5 = snap(v)
    expect(s5.ents[1].x).to_be(5)
    v:ack(s1.seq)
    v:ack(s5.seq)
    frame(rep, { a, b })
    expect(v:snapshot()).to_be_nil()
    -- gone is repeated until acknowledged too
    frame(rep, { a })
    local s7 = snap(v)
    expect(s7.gone[1]).to_be(2)
    frame(rep, { a })
    local s8 = snap(v)
    expect(s8.gone[1]).to_be(2)
    v:ack(s8.seq)
    frame(rep, { a })
    expect(v:snapshot()).to_be_nil()
    -- and reset starts over
    v:reset()
    frame(rep, { a })
    local s = snap(v)
    expect(s.full).to_be(true)
    expect(s.ents[1].prefab).to_be("thing")
  end)

  it("re-reads sleeping entities only now and then, or when touched", function()
    local rep = moon.replica.new({ sleep = 3, rescan = 4 })
    local list = {}
    for i = 1, 8 do list[i] = ent(i, i, 0) end
    local v = rep:view()
    for _ = 1, 6 do
      frame(rep, list)
      snap(v)
    end
    frame(rep, list)
    local st = rep:stats()
    expect(st.asleep > 0).to_be(true)
    expect(st.reads < 32).to_be(true)
    expect(rep:count()).to_be(8) -- asleep, not gone
    -- a change while asleep shows up within `rescan` frames
    list[3].hp = 1
    local found = false
    for _ = 1, 4 do
      frame(rep, list)
      local s = snap(v)
      if s and s.ents and s.ents[3] then found = s.ents[3].hp == 1 end
      if found then break end
    end
    expect(found).to_be(true)
    -- touch: at the next put
    for _ = 1, 5 do frame(rep, list); snap(v) end
    list[5].hp = 2
    rep:touch(5)
    frame(rep, list)
    expect(snap(v).ents[5].hp).to_be(2)
  end)

  it("checks its arguments", function()
    local rep = moon.replica.new()
    expect(function() rep:put(ent(1), F) end).to_throw("frame")
    rep:frame()
    expect(function() rep:put({ x = 1 }, F) end).to_throw("id")
    expect(function() rep:put(ent(1), { "x", 3 }) end).to_throw("strings")
    rep:put(ent(1), F)
    rep:finish()
    expect(function() rep:view():snapshot({ 1, 2 }) end).to_throw("header")
  end)
end)

describe("netplay replication", function()
  it("inherits a prefab's sync list through extends", function()
    moon.world.prefab("rep_base", { sync = { "hp", "mana" }, hp = 3, mana = 1 })
    moon.world.prefab("rep_child", { extends = "rep_base", net_priority = 2 })
    moon.world.prefab("rep_hidden", { extends = "rep_base", net = false })
    local w = moon.world.new()
    local e = w:spawn("rep_child", { x = 1, y = 2 })
    local list = moon.netplay.sync_fields(e)
    expect(table.concat(list, ",", 1, 4)).to_be("hp,mana,x,y")
    expect(moon.netplay.sync_fields(w:spawn("rep_child")) == list).to_be(true)
    expect(moon.netplay.synced(e)).to_be(true)
    expect(moon.netplay.synced(w:spawn("rep_hidden"))).to_be(false)
    local rep = moon.replica.new()
    moon.netplay.replicate(rep, w)
    expect(rep:has(e.id)).to_be(true)
    expect(rep:count()).to_be(2)
  end)

  it("runs client and server systems only in worlds of that side", function()
    local ran = {}
    local sys = { "rep_side_client", "rep_side_server" }
    moon.world.system(sys[1], { side = "client", pre = function(w) ran[#ran + 1] = "client:" .. w.side end })
    moon.world.system(sys[2], { side = "server", pre = function(w) ran[#ran + 1] = "server:" .. w.side end })
    local ok, err = pcall(function()
      moon.world.new({ side = "server" }):update(1 / 60)
      moon.world.new({ side = "client" }):update(1 / 60)
      moon.world.new():update(1 / 60)
    end)
    for i = #moon.world.systems, 1, -1 do
      local n = moon.world.systems[i].name
      if n == sys[1] or n == sys[2] then table.remove(moon.world.systems, i) end
    end
    assert(ok, err)
    expect(table.concat(ran, " ")).to_be("server:server client:client client:both server:both")
  end)

  it("sends a room's snapshots through the replica and hides vanished players", function()
    local netplay = moon.netplay
    moon.world.prefab("rep_hero", {
      apply_input = function(e, input) e.x = e.x + (input.x or 0) end,
      on_destroy = function(e) e.world.state_destroyed = (e.world.state_destroyed or 0) + 1 end,
    })
    local host = netplay.host({
      mode = "authoritative", players = 2,
      spawn_player = function(room, p) return room.world:spawn("rep_hero", { x = 10 * p.index, y = 0 }) end,
    })
    local sessions = {}
    for i = 1, 2 do
      local c, s = moon.net.loopback()
      host:accept(s)
      sessions[i] = netplay.session(c, { name = "r" .. i })
      sessions[i]:join({ mode = "quick" })
    end
    local dt = moon.sys.tick_dt()
    local function run(n, inputs)
      for _ = 1, n do
        netplay.pump()
        host:update(dt)
        for i, s in ipairs(sessions) do
          if s.state == "joined" then s:send_input(inputs and inputs[i] or {}) end
          s:update(dt)
        end
      end
    end
    run(10)
    expect(host.world.side).to_be("server")
    expect(sessions[1].world.side).to_be("client")
    expect(sessions[1].world:count("rep_hero")).to_be(2)
    run(20, { {}, { x = 1 } })
    local p2 = host.world:get(host.players[2].entity)
    local mirror = sessions[1].world:get(p2.id)
    expect(mirror ~= nil).to_be(true)
    expect(p2.x > 20).to_be(true)
    -- a stashed entity leaves the other mirrors without dying there
    host.world:stash(p2, "logout")
    run(4)
    expect(sessions[1].world:get(p2.id)).to_be_nil()
    expect(sessions[1].world.state_destroyed).to_be_nil()
    local st = host.players[1].rep:stats()
    expect(st.known).to_be(1)
  end)
end)
