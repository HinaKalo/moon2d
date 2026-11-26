-- 月下茶馆 — a visual novel that turns into a card duel. Shows: moon.dialogue with branches, choices
-- and hooks; moon.story affinity; CJK text; scene stack (VN -> duel -> VN); a small deck-building
-- card battle with hover/tween animations; save/load of the story with moon.save.
local g, input, util = moon.gfx, moon.input, moon.util

local VN, Duel = {}, {}
local story, runner, box
local W, H

-- ============================================================================ visual novel
local BACKGROUNDS = {
  street = { top = 0x1d2b53ff, bottom = 0x29366fff, lantern = true },
  teahouse = { top = 0x5d275dff, bottom = 0xb13e53ff, lantern = true, table = true },
}

local function draw_portrait(who, x, alpha)
  local col = who == "lin" and 0xef7d57ff or 0x3b5dc9ff
  local hair = who == "lin" and 0x1a1c2cff or 0x94b0c2ff
  local a = math.floor(alpha * 255)
  g.set_color((col & 0xffffff00) | a)
  g.ellipse("fill", x, H - 40, 50, 70)                         -- body
  g.set_color((0xffcd75ff & 0xffffff00) | a)
  g.circle("fill", x, H - 130, 30)                              -- face
  g.set_color((hair & 0xffffff00) | a)
  g.arc("fill", x, H - 136, 32, math.pi, math.pi * 2)            -- hair
  if who == "rival" then g.rect("fill", x - 34, H - 168, 68, 8) end
  g.set_color((0x1a1c2cff & 0xffffff00) | a)
  g.circle("fill", x - 10, H - 128, 3)
  g.circle("fill", x + 10, H - 128, 3)
end

function VN.enter(_, node)
  VN.bg = VN.bg or "street"
  VN.show = VN.show or nil
  VN.portrait_a = 0
  if node then runner:start(node) end
end

function VN.resume(_, node)
  if node then runner:goto_node(node) end
end

function VN.update(dt)
  local line = runner:line()
  if line then
    local data = line.data
    if data.bg then VN.bg = data.bg end
    if data.show and data.show ~= VN.show then
      VN.show = data.show
      VN.portrait_a = 0
    end
  end
  VN.portrait_a = math.min(1, VN.portrait_a + dt * 3)
  box:update(dt)
  if input.pressed("restart") and story:has("finished") then
    VN.restart()
  end
  if input.pressed("save") then
    moon.save.write("vn", { node = runner.node_id })
    VN.toast = "已保存"
    VN.toast_t = 1.5
  end
  if input.pressed("load") and moon.save.exists("vn") then
    local ok, meta = moon.save.read("vn")
    if ok and meta.node then runner:goto_node(meta.node) end
    VN.toast = "已读取"
    VN.toast_t = 1.5
  end
  VN.toast_t = math.max(0, (VN.toast_t or 0) - dt)
end

function VN.draw()
  local bg = BACKGROUNDS[VN.bg]
  g.gradient(0, 0, W, H, bg.top, bg.bottom)
  if bg.lantern then
    local t = moon.sys.time()
    for i, x in ipairs({ 60, 420 }) do
      local sway = math.sin(t * 1.5 + i) * 3
      g.set_color(0xffcd7540)
      g.circle("fill", x + sway, 60, 30 + math.sin(t * 4 + i) * 2)
      g.set_color(0xb13e53ff)
      g.ellipse("fill", x + sway, 60, 12, 16)
      g.set_color(0xffcd75ff)
      g.rect("fill", x + sway - 6, 44, 12, 3)
    end
  end
  if bg.table then
    g.set_color(0x5d3a2aff)
    g.rect("fill", 0, H - 60, W, 60)
    g.set_color(0x1a1c2c80)
    g.rect("fill", 0, H - 60, W, 4)
  end
  if VN.show then draw_portrait(VN.show, W / 2, VN.portrait_a) end
  g.set_color("white")
  box:draw()
  g.print("S 保存   L 读取   Z/空格 继续", 4, 4, { size = 12, color = 0xf4f4f4a0 })
  if (VN.toast_t or 0) > 0 then g.print(VN.toast, 0, 24, { size = 14, align = "center", width = W, color = 0xffcd75ff }) end
  g.print(("好感 %d"):format(story:get("affinity", 0)), 0, 4, { size = 12, align = "right", width = W - 6, color = 0xffcd75ff })
end

function VN.restart()
  story = moon.story.new()
  story:set("affinity", 0)
  runner.story = story
  VN.bg, VN.show = "street", nil
  runner:start("start")
end

-- ============================================================================ card duel
local CARDS = {
  strike = { name = "浓茶", cost = 1, dmg = 6, color = 0xb13e53ff, desc = "造成 6 点伤害" },
  guard = { name = "茶盏", cost = 1, block = 5, color = 0x3b5dc9ff, desc = "获得 5 点护盾" },
  brew = { name = "回甘", cost = 2, heal = 6, draw = 1, color = 0x38b764ff, desc = "回复 6，抽 1 张" },
  steam = { name = "蒸腾", cost = 2, dmg = 4, hits = 2, color = 0xef7d57ff, desc = "造成 4 点伤害两次" },
}
local DECK = { "strike", "strike", "strike", "guard", "guard", "guard", "brew", "steam" }

local function card_pos(i, n)
  local spacing = 78
  local x0 = W / 2 - (n - 1) * spacing / 2
  return x0 + (i - 1) * spacing, H - 70
end

local function shuffle(t) return Duel.rng:shuffle(t) end

local function draw_cards(n)
  for _ = 1, n do
    if #Duel.pile == 0 then
      Duel.pile, Duel.discard = shuffle(Duel.discard), {}
      if #Duel.pile == 0 then return end
    end
    local id = table.remove(Duel.pile)
    local c = { id = id, x = W + 40, y = H - 70, lift = 0, scale = 1 }
    Duel.hand[#Duel.hand + 1] = c
  end
  for i, c in ipairs(Duel.hand) do
    local tx, ty = card_pos(i, #Duel.hand)
    moon.tween.to(c, 0.25, { x = tx, y = ty }, { ease = "out_back" })
  end
end

local function enemy_intent()
  local r = Duel.rng:int(1, 3)
  if r == 1 then return { kind = "attack", value = 7 } end
  if r == 2 then return { kind = "attack", value = 4, hits = 2 } end
  return { kind = "guard", value = 6 }
end

function Duel.enter()
  Duel.rng = moon.rng.new(moon.seed + 99)
  Duel.player = { hp = 30, max = 30, block = 0, energy = 3 }
  Duel.enemy = { hp = 32, max = 32, block = 0, shake = 0 }
  Duel.pile = shuffle(util.copy(DECK))
  Duel.discard, Duel.hand = {}, {}
  Duel.intent = enemy_intent()
  Duel.msg = "你的回合"
  Duel.over = nil
  Duel.fx = moon.fx.particles({ max = 300, life = { 0.3, 0.7 }, speed = { 40, 140 }, spread = math.pi * 2, size = { 5, 0 }, colors = { 0xffcd75ff, 0xb13e5300 }, blend = "add" })
  draw_cards(4)
end

local function hit_enemy(dmg)
  local e = Duel.enemy
  local absorbed = math.min(e.block, dmg)
  e.block = e.block - absorbed
  e.hp = math.max(0, e.hp - (dmg - absorbed))
  e.shake = 0.25
  Duel.fx:emit(20, W / 2, 80)
end

local function play_card(i)
  local c = Duel.hand[i]
  local def = CARDS[c.id]
  local p = Duel.player
  if def.cost > p.energy then
    Duel.msg = "茶力不足"
    return
  end
  p.energy = p.energy - def.cost
  if def.dmg then for _ = 1, def.hits or 1 do hit_enemy(def.dmg) end end
  if def.block then p.block = p.block + def.block end
  if def.heal then p.hp = math.min(p.max, p.hp + def.heal) end
  table.remove(Duel.hand, i)
  Duel.discard[#Duel.discard + 1] = c.id
  if def.draw then draw_cards(def.draw) end
  for k, hc in ipairs(Duel.hand) do
    local tx, ty = card_pos(k, #Duel.hand)
    moon.tween.to(hc, 0.2, { x = tx, y = ty })
  end
  if Duel.enemy.hp <= 0 then Duel.finish(true) end
end

function Duel.finish(won)
  Duel.over = won and "win" or "lose"
  -- the duel was pushed on top of the VN; popping resumes the VN at the result node
  moon.timer.after(1.5, function()
    moon.scene.pop({ transition = "fade", duration = 0.8 }, won and "win" or "lose")
  end)
end

local function end_turn()
  local e, p, it = Duel.enemy, Duel.player, Duel.intent
  for _, c in ipairs(Duel.hand) do Duel.discard[#Duel.discard + 1] = c.id end
  Duel.hand = {}
  e.block = 0
  if it.kind == "attack" then
    for _ = 1, it.hits or 1 do
      local absorbed = math.min(p.block, it.value)
      p.block = p.block - absorbed
      p.hp = math.max(0, p.hp - (it.value - absorbed))
    end
    Duel.shake = 0.3
  else
    e.block = e.block + it.value
  end
  if p.hp <= 0 then
    Duel.finish(false)
    return
  end
  p.block, p.energy = 0, 3
  Duel.intent = enemy_intent()
  Duel.msg = "你的回合"
  draw_cards(4)
end

function Duel.update(dt)
  Duel.fx:update(dt)
  Duel.enemy.shake = math.max(0, Duel.enemy.shake - dt)
  Duel.shake = math.max(0, (Duel.shake or 0) - dt)
  if Duel.over then return end
  local mx, my = input.mouse()
  Duel.hover = nil
  for i = #Duel.hand, 1, -1 do
    local c = Duel.hand[i]
    if math.abs(mx - c.x) < 34 and math.abs(my - c.y) < 48 then
      Duel.hover = i
      break
    end
  end
  for i, c in ipairs(Duel.hand) do
    c.lift = util.damp(c.lift, (i == Duel.hover or i == Duel.key_sel) and 14 or 0, 16, dt)
  end
  -- keyboard: left/right picks, confirm plays, E ends turn
  if #Duel.hand > 0 then
    Duel.key_sel = util.clamp(Duel.key_sel or 1, 1, #Duel.hand)
    if input.pressed("left") then Duel.key_sel = math.max(1, Duel.key_sel - 1) end
    if input.pressed("right") then Duel.key_sel = math.min(#Duel.hand, Duel.key_sel + 1) end
  end
  if input.pressed("click") and Duel.hover then play_card(Duel.hover)
  elseif input.pressed("confirm") and Duel.key_sel and Duel.hand[Duel.key_sel] then play_card(Duel.key_sel) end
  if input.pressed("end_turn") then end_turn() end
end

local function bar(x, y, w, value, max, color, label)
  g.set_color(0x1a1c2cff)
  g.rect("fill", x, y, w, 10, 2)
  g.set_color(color)
  g.rect("fill", x, y, w * value / max, 10, 2)
  g.print(label, x, y - 1, { size = 12, width = w, align = "center" })
end

local function draw_card(c, hovered)
  local def = CARDS[c.id]
  local x, y = c.x, c.y - c.lift
  g.push()
  g.translate(x, y)
  g.set_color(0x1a1c2c90)
  g.rect("fill", -32, -44, 68, 96, 6)
  g.set_color(0xf4f4f4ff)
  g.rect("fill", -34, -48, 68, 96, 6)
  g.set_color(def.color)
  g.rect("fill", -30, -44, 60, 34, 4)
  g.set_color(def.cost <= Duel.player.energy and 0xffcd75ff or 0x94b0c2ff)
  g.circle("fill", -26, -40, 9)
  g.print(tostring(def.cost), -30, -47, { size = 12, color = 0x1a1c2cff })
  g.print(def.name, -30, -2, { size = 14, width = 60, align = "center", color = 0x1a1c2cff })
  g.print(def.desc, -30, 16, { size = 10, width = 60, align = "center", color = 0x333c57ff })
  if hovered then
    g.set_color(0xffcd75ff)
    g.rect("line", -34, -48, 68, 96, 6)
  end
  g.pop()
end

function Duel.draw()
  g.gradient(0, 0, W, H, 0x1d2b53ff, 0x5d275dff)
  local sx = (Duel.shake or 0) > 0 and moon.rng.float(-3, 3) or 0
  g.push()
  g.translate(sx, 0)
  -- enemy
  local e = Duel.enemy
  local ex = W / 2 + (e.shake > 0 and math.sin(e.shake * 80) * 4 or 0)
  draw_portrait("rival", ex, 1)
  g.pop()
  g.set_color(0x1a1c2cc0)
  g.rect("fill", 0, 0, W, H)          -- dim the portrait into the background
  g.set_color("white")
  bar(W / 2 - 60, 20, 120, e.hp, e.max, 0xb13e53ff, ("茶客 %d/%d"):format(e.hp, e.max) .. (e.block > 0 and ("  盾" .. e.block) or ""))
  local it = Duel.intent
  local intent_text = it.kind == "attack" and (("意图：攻击 %d"):format(it.value) .. (it.hits and (" x" .. it.hits) or "")) or ("意图：防御 %d"):format(it.value)
  g.print(intent_text, 0, 36, { size = 12, align = "center", width = W, color = 0xffcd75ff })
  local p = Duel.player
  bar(10, H - 150, 120, p.hp, p.max, 0x38b764ff, ("你 %d/%d"):format(p.hp, p.max) .. (p.block > 0 and ("  盾" .. p.block) or ""))
  g.print(("茶力 %d/3"):format(p.energy), 10, H - 135, { size = 14, color = 0xffcd75ff })
  g.print(("牌堆 %d  弃牌 %d"):format(#Duel.pile, #Duel.discard), W - 130, H - 150, { size = 12, color = 0x94b0c2ff })
  g.print("点击/Z 出牌   ←→ 选择   E 结束回合", 0, 6, { size = 12, align = "right", width = W - 8, color = 0x94b0c2ff })
  for i, c in ipairs(Duel.hand) do
    if i ~= Duel.hover then draw_card(c, i == Duel.key_sel) end
  end
  if Duel.hover then draw_card(Duel.hand[Duel.hover], true) end
  Duel.fx:draw()
  g.print(Duel.msg, 10, 10, { size = 14 })
  if Duel.over then
    g.print(Duel.over == "win" and "胜利！" or "落败……", 0, H / 2 - 30, { size = 32, align = "center", width = W, color = Duel.over == "win" and 0xa7f070ff or 0xff6b97ff })
  end
  g.set_color("white")
end

-- ============================================================================ boot
function moon.load()
  W, H = g.dimensions()
  input.bind("confirm", { "z", "space", "enter", "pad:a" })
  input.bind("up", { "up", "pad:dpup" })
  input.bind("down", { "down", "pad:dpdown" })
  input.bind("left", { "left", "pad:dpleft" })
  input.bind("right", { "right", "pad:dpright" })
  input.bind("click", { "mouse:left" })
  input.bind("end_turn", { "e", "pad:y" })
  input.bind("save", { "s" })
  input.bind("load", { "l" })
  input.bind("restart", { "r" })
  story = moon.story.new()
  story:set("affinity", 0)
  runner = moon.dialogue.new(require("story"), {
    story = story,
    hooks = { start_duel = function() moon.scene.push(Duel, { transition = "circle", duration = 0.8 }) end },
  })
  box = moon.dialogue.box(runner, { h = 84, cps = 28, size = 16, bg = 0x1a1c2ce8, name_color = 0xffcd75ff })
  moon.save.provider("story", function() return story:serialize() end, function(d) story:deserialize(d) end)
  moon.scene.switch(VN, nil, "start")
end
