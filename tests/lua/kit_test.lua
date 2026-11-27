-- moon.kit: every gameplay kit, on plain data
local t = moon.test
local describe, it, expect = t.describe, t.it, t.expect
local kit = moon.kit
local P = moon.pack

-- content tables the kits look up by id (what moon.app loads from data/*.lua)
moon.data.load("items", {
  { id = "potion", name = "Potion", value = 10, max_stack = 5 },
  { id = "gel", name = "Gel", value = 2 },
  { id = "sword", name = "Sword", slot = "weapon", stats = { atk = 4 }, value = 40 },
  { id = "ring", name = "Ring", slot = { "ring1", "ring2" }, mul = { speed = 0.1 }, value = 30 },
  { id = "axe", name = "Axe" }, { id = "wood", name = "Wood" }, { id = "stone", name = "Stone" },
})
moon.data.load("statuses", { { id = "slow", duration = 2, mods = { { "speed", "mul", -0.5 } }, max_stacks = 2, debuff = true },
                             { id = "poison", duration = 3, tick = 1, damage = 2, debuff = true } })
moon.data.load("loot", {
  slime = { id = "slime", always = { { item = "gel", n = 1 } }, entries = { { item = "potion", weight = 1 }, { nothing = true, weight = 1 }, { table = "gems", weight = 2 } } },
  gems = { id = "gems", entries = { { item = "ruby", weight = 1, rarity = "rare" } } },
})
moon.data.load("recipes", { axe = { id = "axe", inputs = { wood = 2, stone = 1 }, outputs = { axe = 1 }, station = "bench", time = 2 } })
moon.data.load("quests", {
  slimes = { id = "slimes", title = "Slimes", ordered = true, rewards = { gold = 50 }, next = "report",
             objectives = { { kind = "kill", target = "slime", n = 2 }, { kind = "talk", target = "mayor" } } },
  report = { id = "report", objectives = { { kind = "have", target = "gel", n = 3 } } },
})
moon.data.load("shops", { village = { id = "village", buy_rate = 0.5, stock = { { item = "potion", price = 10 }, { item = "sword", price = { gold = 40 }, qty = 1 }, { item = "ring", price = 5, requires = "vip" } } } })
moon.data.load("waves", { test = { id = "test", { delay = 0.5, spawn = { { "w_mob", 2, every = 0.25, at = "a" } } }, { wait = "clear", spawn = { { "w_mob", 1, at = "b" } } } } })

describe("kit.stats", function()
  it("applies add, multiply and override in order and by source", function()
    local s = kit.stats.new({ str = 5, speed = 60, max_hp = 30 }, { hp = "max_hp" })
    expect(kit.stats.pool(s, "hp")).to_be(30)
    kit.stats.add(s, "str", 3, "equip:weapon")
    kit.stats.mul(s, "str", 0.5, "buff")
    expect(kit.stats.get(s, "str")).to_be(12)
    kit.stats.set(s, "speed", 0, "root")
    expect(kit.stats.get(s, "speed")).to_be(0)
    kit.stats.remove(s, "root")
    kit.stats.remove(s, "buff")
    expect(kit.stats.get(s, "speed")).to_be(60)
    expect(kit.stats.get(s, "str")).to_be(8)
    kit.stats.change(s, "hp", -40)
    expect(kit.stats.empty(s, "hp")).to_be(true)
  end)

  it("levels up through a curve and fills pools", function()
    local s = kit.stats.new({ max_hp = 10 }, { hp = "max_hp" })
    kit.stats.change(s, "hp", -5)
    local gained = kit.stats.gain_xp(s, 250, { base = 100, growth = 1.5 }, { max_hp = 5 })
    expect(gained).to_be(2)       -- 100 for level 2, 150 for level 3
    expect(s.level).to_be(3)
    expect(s.xp).to_be(0)
    expect(kit.stats.pool(s, "hp")).to_be(20)
  end)
end)

describe("kit.status", function()
  it("stacks modifiers, ticks and expires", function()
    local s = kit.stats.new({ speed = 100 })
    local st = kit.status.new()
    kit.status.apply(st, "slow", nil, s)
    kit.status.apply(st, "slow", nil, s)
    kit.status.apply(st, "slow", nil, s) -- max 2 stacks
    expect(kit.status.stacks(st, "slow")).to_be(2)
    expect(kit.stats.get(s, "speed")).to_be(0)
    kit.status.apply(st, "poison", nil, s)
    local ticks = 0
    for _ = 1, 4 do
      for _, ev in ipairs(kit.status.update(st, 1, s)) do if ev[1] == "tick" then ticks = ticks + 1 end end
    end
    expect(ticks).to_be(3)
    expect(kit.status.has(st, "slow")).to_be(false)
    expect(kit.stats.get(s, "speed")).to_be(100)
    kit.status.apply(st, "slow", nil, s)
    kit.status.clear(st, "debuffs", s)
    expect(#st.list).to_be(0)
  end)
end)

describe("kit.combat and kit.abilities", function()
  it("computes damage with defense, resistance and crits", function()
    local a = kit.stats.new({ atk = 20, crit = 1 })
    local d = kit.stats.new({ def = 100, resist_fire = 0.5 }, nil)
    local hit = kit.combat.damage(a, d, { power = 20, element = "fire", crit_mult = 2 })
    expect(hit.crit).to_be(true)
    expect(hit.amount).to_be(20) -- 40 * 100/200 * 0.5 * 2
  end)

  it("tracks cooldowns, costs and charges", function()
    kit.abilities.define("bolt", { cooldown = 1, cost = { mp = 3 } })
    kit.abilities.define("dash", { charges = 2, recharge = 1 })
    local used = 0
    kit.abilities.on("bolt", function() used = used + 1 return "zap" end)
    local s = kit.stats.new({ max_mp = 5 }, { mp = "max_mp" })
    local ab = kit.abilities.new({ "bolt", "dash" })
    local ok, r = kit.abilities.use(ab, "bolt", s)
    expect(ok).to_be(true)
    expect(r).to_be("zap")
    local ok2, why = kit.abilities.use(ab, "bolt", s)
    expect(ok2).to_be(false)
    expect(why).to_be("cooldown")
    kit.abilities.update(ab, 1)
    local _, why3 = kit.abilities.use(ab, "bolt", s)
    expect(why3).to_be("cost")
    expect(kit.abilities.use(ab, "dash")).to_be(true)
    expect(kit.abilities.use(ab, "dash")).to_be(true)
    expect(select(2, kit.abilities.use(ab, "dash"))).to_be("charges")
    kit.abilities.update(ab, 1)
    expect(kit.abilities.use(ab, "dash")).to_be(true)
    expect(used).to_be(1)
  end)
end)

describe("kit.inventory, equipment, wallet, shop, crafting", function()
  it("stacks, removes, moves and sorts", function()
    local inv = kit.inventory.new(4)
    local added, left = kit.inventory.add(inv, "potion", 12) -- max_stack 5
    expect(added).to_be(12)
    expect(left).to_be(0)
    expect(#kit.inventory.items(inv)).to_be(3)
    local _, left2 = kit.inventory.add(inv, "gel", 200)
    expect(left2).to_be(101)
    expect(kit.inventory.remove(inv, "potion", 6)).to_be(6)
    expect(kit.inventory.count(inv, "potion")).to_be(6)
    kit.inventory.sort(inv)
    expect(kit.inventory.count(inv, "potion")).to_be(6)
    expect(kit.inventory.free(inv) >= 1).to_be(true)
  end)

  it("equips items as stat modifiers", function()
    local s = kit.stats.new({ atk = 1, speed = 100 })
    local inv = kit.inventory.new(4)
    kit.inventory.add(inv, "sword")
    kit.inventory.add(inv, "ring")
    local eq = kit.equipment.new({ "weapon", "ring1", "ring2" })
    expect(kit.equipment.equip_from(eq, inv, 1, s)).to_be("weapon")
    expect(kit.stats.get(s, "atk")).to_be(5)
    expect(kit.equipment.equip_from(eq, inv, 2, s)).to_be("ring1")
    expect(kit.stats.get(s, "speed")).to_be_near(110, 1e-9)
    kit.equipment.unequip(eq, "weapon", s, inv)
    expect(kit.stats.get(s, "atk")).to_be(1)
    expect(kit.inventory.count(inv, "sword")).to_be(1)
  end)

  it("buys and sells with stock and conditions", function()
    local w = kit.wallet.new({ gold = 60 })
    local inv = kit.inventory.new(8)
    local sh = kit.shop.new("village")
    expect(kit.shop.buy(sh, 2, w, inv)).to_be(true)
    expect(select(2, kit.shop.buy(sh, 2, w, inv))).to_be("stock")
    expect(select(2, kit.shop.buy(sh, 3, w, inv))).to_be("locked")
    expect(kit.shop.buy(sh, 3, w, inv, function(c) return c == "vip" end)).to_be(true)
    expect(kit.wallet.get(w, "gold")).to_be(15)
    expect(kit.shop.buy(sh, 1, w, inv)).to_be(true)
    expect(select(2, kit.shop.buy(sh, 1, w, inv))).to_be("price")
    expect(kit.shop.sell(sh, w, inv, 1)).to_be(20) -- sword: value 40 * 0.5
    expect(kit.wallet.get(w, "gold")).to_be(25)
    local offers = kit.shop.offers(sh, nil, w)
    expect(offers[2].reason).to_be("stock")
  end)

  it("crafts instantly or over time at a station", function()
    local inv = kit.inventory.new(8)
    kit.inventory.add(inv, "wood", 3)
    local ok, missing = kit.crafting.can(inv, "axe", "bench")
    expect(ok).to_be(false)
    expect(missing.stone).to_be(1)
    kit.inventory.add(inv, "stone", 2)
    expect(select(2, kit.crafting.can(inv, "axe", nil)).station).to_be("bench")
    local q = kit.crafting.queue()
    expect(kit.crafting.start(q, inv, "axe", "bench")).to_be(true)
    expect(kit.inventory.count(inv, "wood")).to_be(1)
    expect(#kit.crafting.update(q, 1, inv)).to_be(0)
    expect(#kit.crafting.update(q, 1.5, inv)).to_be(1)
    expect(kit.inventory.count(inv, "axe")).to_be(1)
  end)
end)

describe("kit.loot and kit.ledger", function()
  it("rolls reproducibly from a seeded stream, with nested tables", function()
    local function roll_many(seed)
      local rng = moon.rng.new(seed)
      local all = {}
      for _ = 1, 40 do
        for _, d in ipairs(kit.loot.roll("slime", rng)) do all[#all + 1] = d.item end
      end
      return table.concat(all, ",")
    end
    expect(roll_many(5)).to_be(roll_many(5))
    local s = roll_many(5)
    expect(s:find("ruby", 1, true) ~= nil).to_be(true)
    expect(select(2, s:gsub("gel", ""))).to_be(40)
    expect(kit.loot.chance("slime", "ruby")).to_be_near(0.5, 1e-9)
    local merged = kit.loot.merge({ { item = "gel", n = 1 }, { item = "gel", n = 2 } })
    expect(#merged).to_be(1)
    expect(merged[1].n).to_be(3)
  end)

  it("grants once per id", function()
    local l = kit.ledger.new()
    local n = 0
    kit.ledger.once(l, "chest1", function() n = n + 1 end)
    kit.ledger.once(l, "chest1", function() n = n + 1 end)
    local l2 = P.decode(P.encode(l))
    expect(kit.ledger.once(l2, "chest1")).to_be(false)
    expect(n).to_be(1)
  end)
end)

describe("kit.quests", function()
  it("advances ordered objectives, completes once and chains", function()
    local log = kit.quests.new()
    kit.quests.start(log, "slimes")
    kit.quests.notify(log, "talk", "mayor") -- not yet: ordered
    expect(kit.quests.progress(log, "slimes")[2].have).to_be(0)
    kit.quests.notify(log, "kill", "slime")
    kit.quests.notify(log, "kill", "slime")
    kit.quests.notify(log, "kill", "slime")
    expect(kit.quests.progress(log, "slimes")[1].have).to_be(2)
    kit.quests.notify(log, "talk", "mayor")
    expect(kit.quests.status(log, "slimes")).to_be("ready")
    local paid = 0
    expect(kit.quests.complete(log, "slimes", function(r) paid = paid + r.gold end)).to_be(true)
    expect(kit.quests.complete(log, "slimes", function(r) paid = paid + r.gold end)).to_be(false)
    expect(paid).to_be(50)
    expect(kit.quests.status(log, "report")).to_be("active")
    kit.quests.notify(log, "have", "gel", 3)
    expect(kit.quests.status(log, "report")).to_be("ready")
  end)

  it("counts kills from a world", function()
    moon.world.prefab("q_slime", { tags = { "slime" }, health = { hp = 1, max = 1 } })
    local w = moon.world.new()
    local log = kit.quests.new()
    kit.quests.start(log, "slimes")
    kit.quests.watch(log, w)
    w:spawn("q_slime"):damage(5)
    w:spawn("q_slime"):damage(5)
    expect(kit.quests.progress(log, "slimes")[1].done).to_be(true)
  end)
end)

describe("kit.waves and kit.ai", function()
  it("spawns waves, waits for a clear field, then finishes", function()
    moon.world.prefab("w_mob", { tags = { "enemy" } })
    local w = moon.world.new()
    local wv = kit.waves.new("test")
    local events = {}
    local opts = { points = { a = { 10, 20 }, b = { 30, 40 } } }
    for _ = 1, 60 do
      for _, ev in ipairs(kit.waves.update(wv, 0.1, w, opts)) do events[#events + 1] = ev[1] end
    end
    expect(w:count("w_mob")).to_be(2)
    expect(kit.waves.current(wv)).to_be(1)
    for _, e in ipairs({ table.unpack(w:tagged("enemy")) }) do e:kill() end
    for _ = 1, 5 do kit.waves.update(wv, 0.1, w, opts) end
    expect(w:count("w_mob")).to_be(1)
    expect(w:find("w_mob").x).to_be(30)
    w:find("w_mob"):kill()
    local done = false
    for _ = 1, 5 do
      for _, ev in ipairs(kit.waves.update(wv, 0.1, w, opts)) do if ev[1] == "done" then done = true end end
    end
    expect(done).to_be(true)
  end)

  it("chases, winds up and attacks, taking turns through tokens", function()
    local hits = 0
    moon.world.prefab("ai_hero", { tags = { "player" } })
    moon.world.prefab("ai_goblin", {
      speed = 50, ai = { kind = "melee", sight = 200, reach = 10, windup = 0.2, recover = 0.3, topdown = true, tokens = 1 },
      update = function(e, dt) kit.ai.update(e, dt) end,
      on_ai_attack = function() hits = hits + 1 end,
    })
    local w = moon.world.new()
    w.ai_tokens = 1
    local hero = w:spawn("ai_hero", { x = 100, y = 0 })
    local g1 = w:spawn("ai_goblin", { x = 0, y = 0 })
    local g2 = w:spawn("ai_goblin", { x = 0, y = 5 })
    for _ = 1, 240 do w:update(1 / 60) end
    expect(hits >= 2).to_be(true)
    expect(math.abs(g1.x - hero.x) < 15).to_be(true)
    local snap = w:snapshot()
    for _ = 1, 30 do w:update(1 / 60) end
    local h1 = w:hash()
    w:restore(snap)
    for _ = 1, 30 do w:update(1 / 60) end
    expect(w:hash()).to_be(h1) -- AI state is plain data: rollback-safe
    expect(g2 ~= nil).to_be(true)
  end)
end)

describe("kit.progress and kit.checkpoint", function()
  it("unlocks achievements from statistics", function()
    moon.prefs.reset_cache()
    kit.progress.define({ first = { title = "First", stat = "kills", goal = 1 }, ten = { stat = "kills", goal = 10 } })
    kit.progress.reset()
    local unlocked = {}
    kit.progress.on_unlock = function(id) unlocked[#unlocked + 1] = id end
    expect(kit.progress.add("kills", 1)[1]).to_be("first")
    kit.progress.add("kills", 20)
    expect(kit.progress.unlocked("ten")).to_be(true)
    expect(#unlocked).to_be(2)
    kit.progress.reset()
    kit.progress.on_unlock = nil
  end)

  it("remembers respawn points and eases damage after failures", function()
    kit.checkpoint.reach("gate", 10, 20, { autosave = false })
    local e = { x = 0, y = 0 }
    kit.checkpoint.respawn(e)
    expect(e.x).to_be(10)
    for _ = 1, 5 do kit.checkpoint.failed() end
    expect(kit.checkpoint.assist()).to_be(0.92)
  end)
end)

describe("genre kits", function()
  it("dice: expressions, keep, ranges, advantage", function()
    local rng = moon.rng.new(3)
    local r = kit.dice.roll("2d6+3", rng)
    expect(#r.rolls).to_be(2)
    expect(r.total).to_be(r.rolls[1] + r.rolls[2] + 3)
    expect(select(1, kit.dice.range("3d6-2"))).to_be(1)
    expect(select(2, kit.dice.range("3d6-2"))).to_be(16)
    expect(kit.dice.average("2d8+1")).to_be(10)
    local k = kit.dice.roll("4d6kh3", rng)
    expect(#k.rolls).to_be(4)
    local adv = kit.dice.roll("1d20", rng, "advantage")
    expect(adv.total >= adv.other).to_be(true)
    expect(function() kit.dice.roll("2x6") end).to_throw("cannot read")
  end)

  it("cards: draw, reshuffle, play and survive a save", function()
    local deck = kit.cards.new({ "a", "b", "c", "d", "e" }, 42)
    expect(#kit.cards.draw(deck, 3)).to_be(3)
    kit.cards.play(deck, 1)
    kit.cards.discard_hand(deck)
    local copy = P.decode(P.encode(deck))
    local d1 = kit.cards.draw(deck, 5)
    local d2 = kit.cards.draw(copy, 5)
    expect(table.concat(d1, ",")).to_be(table.concat(d2, ","))
    expect(#kit.cards.all(deck)).to_be(5)
  end)

  it("turns: initiative, attacks, plug-in modules and a winner", function()
    local function actor(id, side, speed, atk, hp)
      return { id = id, side = side, stats = kit.stats.new({ atk = atk, def = 0, speed = speed, max_hp = hp, crit = 1 }, { hp = "max_hp" }) }
    end
    local b = kit.turns.new({ actors = { actor("hero", "party", 9, 10, 30), actor("slime", "enemy", 3, 2, 25) },
                              modules = { kit.turns.modules.one_more } })
    expect(kit.turns.current(b).id).to_be("hero")
    kit.turns.act(b, { kind = "attack", target = "slime" }) -- crit: one more
    expect(kit.turns.current(b).id).to_be("hero")
    kit.turns.act(b, { kind = "attack", target = "slime" })
    expect(kit.turns.over(b)).to_be("party")
    expect(#b.log >= 3).to_be(true)
  end)

  it("td: creeps walk the path, towers shoot, leaks cost lives", function()
    local td = kit.td.new({ paths = { { { 0, 0 }, { 100, 0 } } }, lives = 3 })
    kit.td.spawn(td, { hp = 10, speed = 50, reward = 4 })
    kit.td.spawn(td, { hp = 1000, speed = 50 })
    kit.td.build(td, { x = 50, y = 10, range = 30, rate = 10, damage = 4, slow = { factor = 0.5, time = 1 } })
    local kills, leaks = 0, 0
    for _ = 1, 400 do
      for _, ev in ipairs(kit.td.update(td, 1 / 60)) do
        if ev[1] == "kill" then kills = kills + ev[3] end
        if ev[1] == "leak" then leaks = leaks + 1 end
      end
    end
    expect(kills).to_be(4)
    expect(leaks).to_be(1)
    expect(td.lives).to_be(2)
  end)

  it("tactics: moves blocked by enemies, forecasts, AI attacks", function()
    local g = moon.path.grid(6, 3)
    local tac = kit.tactics.new(g)
    local function unit(id, side, x, y, atk, hp)
      return kit.tactics.add(tac, { id = id, side = side, x = x, y = y, move = 3, range = 1,
        stats = kit.stats.new({ atk = atk, def = 0, max_hp = hp }, { hp = "max_hp" }) })
    end
    unit("knight", "player", 0, 1, 6, 20)
    unit("orc", "enemy", 2, 1, 5, 12)
    local cells = kit.tactics.moves(tac, "knight")
    for _, c in ipairs(cells) do expect(c.x == 2 and c.y == 1).to_be(false) end
    expect(kit.tactics.move(tac, "knight", 1, 1)).to_be(true)
    local f = kit.tactics.forecast(tac, "knight", "orc")
    expect(f.damage).to_be(6)
    expect(f.counter).to_be(5)
    kit.tactics.attack(tac, "knight", "orc")
    expect(kit.stats.pool(kit.tactics.unit(tac, "orc").stats, "hp")).to_be(6)
    kit.tactics.end_turn(tac)
    local acts = kit.tactics.ai_turn(tac)
    expect(acts[1].target).to_be("knight")
  end)
end)
