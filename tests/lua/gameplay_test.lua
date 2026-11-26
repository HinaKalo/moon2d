-- Gameplay runtime: ecs, fsm, bt, grid, undo, story, dialogue, locale, data, scene, camera, anim.
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect

describe("ecs", function()
  it("queries, systems and deferred destroy", function()
    local w = moon.ecs.world()
    local a = w:spawn({ pos = { x = 0 }, vel = { x = 1 } })
    local b = w:spawn({ pos = { x = 0 } })
    w:system("move", { "pos", "vel" }, function(e, dt) e.pos.x = e.pos.x + e.vel.x * dt end)
    w:system("kill", { "pos" }, function(e) if e.pos.x > 3 then w:destroy(e) end end)
    w:update(1)
    expect(a.pos.x).to_be(1)
    expect(w:count("pos", "vel")).to_be(1)
    w:add(b, "vel", { x = 5 })
    expect(w:count("pos", "vel")).to_be(2)
    w:update(1)
    expect(w:count()).to_be(1)   -- b moved to 5 and was destroyed, a is at 2
    expect(w:count("vel")).to_be(1)
    w:remove(a, "vel")
    expect(w:count("vel")).to_be(0)
  end)
end)

describe("fsm", function()
  it("enters, updates and exits states", function()
    local log = {}
    local m = moon.fsm.new({}, {
      idle = { enter = function() log[#log + 1] = "enter idle" end, update = function(_, _, f) if f.time >= 0.2 then f:go("run") end end, exit = function() log[#log + 1] = "exit idle" end },
      run = { enter = function() log[#log + 1] = "enter run" end },
    }, "idle")
    m:update(0.1); m:update(0.1)
    expect(m.state).to_be("run")
    expect(log).to_equal({ "enter idle", "exit idle", "enter run" })
  end)
end)

describe("bt", function()
  it("sequence with wait runs over several ticks", function()
    local bt = moon.bt
    local hits = 0
    local brain = bt.new(bt.sequence({ bt.wait(0.2), bt.action(function() hits = hits + 1; return true end) }))
    expect(brain:tick({}, 0.1)).to_be("running")
    expect(brain:tick({}, 0.1)).to_be("success")
    expect(hits).to_be(1)
  end)
  it("selector falls back and conditions gate", function()
    local bt = moon.bt
    local agent = { see = false, did = nil }
    local brain = bt.new(bt.selector({
      bt.sequence({ bt.condition(function(a) return a.see end), bt.action(function(a) a.did = "chase"; return true end) }),
      bt.action(function(a) a.did = "wander"; return true end),
    }))
    brain:tick(agent, 0.016)
    expect(agent.did).to_be("wander")
    agent.see = true
    brain:tick(agent, 0.016)
    expect(agent.did).to_be("chase")
  end)
end)

describe("grid", function()
  it("flood fill and runs", function()
    local g = moon.grid.from_strings({ "..#", ".##", "..." })
    local region = g:flood(0, 0, function(v) return v == "." end)
    expect(#region).to_be(6)
    local m = moon.grid.from_strings({ "aaab", "cdeb", "fghb" })
    local runs = m:find_runs(3)
    expect(#runs).to_be(2)
  end)
  it("hex conversions round-trip", function()
    local hex = moon.grid.hex
    for _, c in ipairs({ { 0, 0 }, { 3, 2 }, { 5, 7 } }) do
      local x, y = hex.to_pixel(c[1], c[2], 10)
      local cc, rr = hex.from_pixel(x, y, 10)
      expect(cc).to_be(c[1])
      expect(rr).to_be(c[2])
    end
    expect(hex.distance(0, 0, 3, 0)).to_be(3)
  end)
end)

describe("undo", function()
  it("undo/redo and batches", function()
    local h = moon.undo.new()
    local v = 0
    local function add(n) h:run({ redo = function() v = v + n end, undo = function() v = v - n end }) end
    add(1)
    h:batch(function() add(10); add(100) end)
    expect(v).to_be(111)
    h:undo()
    expect(v).to_be(1)
    h:redo()
    expect(v).to_be(111)
    h:undo(); h:undo()
    expect(v).to_be(0)
    expect(h:can_undo()).to_be(false)
  end)
end)

describe("story", function()
  it("conditions with defaults, arcs and watchers", function()
    local s = moon.story.new()
    local seen = {}
    s:watch("karma", function(new, old) seen[#seen + 1] = tostring(old) .. "->" .. new end)
    s:set("karma", 0)
    s:inc("karma", 5)
    expect(seen).to_equal({ "nil->0", "0->5" })
    expect(s:check("karma >= 5 and not met_witch")).to_be(true)
    s:tag("met_witch")
    expect(s:check("met_witch")).to_be(true)
    local entered = false
    s:define_arc("village", { initial = "calm", transitions = { { from = "calm", to = "burning", when = "bandits" } } })
    s:on_arc("village", "burning", function() entered = true end)
    expect(s:arc("village")).to_be("calm")
    s:tag("bandits")
    expect(s:arc("village")).to_be("burning")
    expect(entered).to_be(true)
    expect(s:check("arc_village == 'burning'")).to_be(true)
    s:choose("spare", "yes")
    expect(s:check("choice_spare == 'yes'")).to_be(true)
    local copy = moon.story.new()
    copy:deserialize(moon.json.decode(moon.json.encode(s:serialize())))
    expect(copy:get("karma")).to_be(5)
    expect(copy:has("met_witch")).to_be(true)
  end)
end)

describe("dialogue", function()
  it("walks nodes, filters choices and runs actions", function()
    local s = moon.story.new()
    s:set("gold", 5)
    local d = moon.dialogue.new({
      start = { speaker = "Witch", text = "Hello {name}, you have {gold} gold.", next = "ask" },
      ask = { text = "Buy?", choices = {
        { text = "Potion", cond = "gold >= 10", next = "buy" },
        { text = "Leave", actions = { { "tag", "left_shop" } } },
      } },
      buy = { text = "Thanks" },
    }, { story = s, vars = { name = "Ada" } })
    d:start()
    local line = d:line()
    expect(line.text).to_be("Hello Ada, you have 5 gold.")
    d:advance()
    line = d:line()
    expect(#line.choices).to_be(1)
    expect(line.choices[1].text).to_be("Leave")
    d:choose(line.choices[1].index)
    expect(d.done).to_be(true)
    expect(s:has("left_shop")).to_be(true)
  end)
end)

describe("locale", function()
  it("translates with vars, plurals and fallback", function()
    local L = moon.locale
    L.load("en", { greet = "Hello {name}", coins = { one = "{n} coin", other = "{n} coins" }, menu = { start = "Start" } })
    L.load("zh", { greet = "你好，{name}" })
    L.set("zh")
    expect(L.t("greet", { name = "Ada" })).to_be("你好，Ada")
    expect(L.t("menu.start")).to_be("Start")
    L.set("en")
    expect(L.t("coins", { n = 1 })).to_be("1 coin")
    expect(L.t("coins", { n = 3 })).to_be("3 coins")
  end)
end)

describe("data", function()
  it("validates schemas and references", function()
    local D = moon.data
    D.schema("items", { id = "string", price = "number", kind = { "weapon", "potion" } })
    D.load("items", { { id = "sword", price = 10, kind = "weapon" }, { id = "elixir", price = 5, kind = "potion" } })
    D.load("enemies", { { id = "slime", drops = { "elixir", "gem" } } })
    D.ref("enemies", "drops", "items")
    local problems = D.validate()
    expect(#problems).to_be(1)
    expect(problems[1]).to_contain("gem")
    expect(D.get("items", "sword").price).to_be(10)
  end)
end)

describe("scene", function()
  it("push/pop/switch call lifecycle callbacks", function()
    local S = moon.scene
    local log = {}
    local A = { enter = function() log[#log + 1] = "A+" end, exit = function() log[#log + 1] = "A-" end, pause = function() log[#log + 1] = "A||" end, resume = function() log[#log + 1] = "A>" end }
    local B = { enter = function() log[#log + 1] = "B+" end, exit = function() log[#log + 1] = "B-" end }
    S.switch(A)
    S.push(B)
    S.pop()
    S.switch(B)
    expect(log).to_equal({ "A+", "A||", "B+", "B-", "A>", "A-", "B+" })
    S.clear()
    expect(S.depth()).to_be(0)
  end)
end)

describe("camera", function()
  it("maps between world and screen and respects bounds", function()
    local cam = moon.camera.new({ x = 100, y = 50, zoom = 2, w = 320, h = 180, pixel_snap = false })
    local sx, sy = cam:to_screen(100, 50)
    expect(sx).to_be(160)
    expect(sy).to_be(90)
    local wx, wy = cam:to_world(sx + 20, sy)
    expect(wx).to_be(110)
    expect(wy).to_be(50)
    cam:set_bounds(0, 0, 200, 200)
    cam:look_at(0, 0)
    expect(cam.x).to_be(80)   -- half view width / zoom
  end)
end)

describe("anim", function()
  it("advances frames, loops and fires events", function()
    local img = moon.gfx.new_image(64, 16)
    local sheet = moon.anim.sheet(img, 16, 16)
    expect(#sheet.frames).to_be(4)
    local events = {}
    local a = moon.anim.new(sheet, {
      walk = { frames = { 1, 2, 3 }, fps = 10, events = { [3] = "step" } },
      once = { frames = { 4 }, duration = 0.1, loop = false, next = "walk" },
    }, "walk")
    a.on_event = function(name) events[#events + 1] = name end
    a:update(0.25)
    expect(a:frame()).to_be(3)
    expect(events).to_equal({ "step" })
    a:update(0.1)
    expect(a:frame()).to_be(1)
    a:play("once")
    a:update(0.15)
    expect(a.name).to_be("walk")
  end)
end)
