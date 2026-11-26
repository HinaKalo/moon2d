-- HUD: health/qi, enemy bars, boss bar, combo counter with style rank (D → SSS), callouts for the
-- six contextual moves, wave banners and the move list (Tab).
local g = moon.gfx
local feel = moon.feel

local M = {
  combo = 0, combo_t = 0, best_combo = 0,
  style = 0, rank = 1, rank_pop = 0, recent = {},
  callouts = {}, small = {}, banner = nil, show_moves = false,
}

M.RANKS = {
  { name = "D", need = 0, color = 0x94b0c2ff, word = "Dull" },
  { name = "C", need = 90, color = 0x73eff7ff, word = "Cool" },
  { name = "B", need = 200, color = 0x38b764ff, word = "Bravo" },
  { name = "A", need = 340, color = 0xffcd75ff, word = "Awesome" },
  { name = "S", need = 520, color = 0xef7d57ff, word = "Stylish" },
  { name = "SS", need = 740, color = 0xff6b97ff, word = "Sensational" },
  { name = "SSS", need = 1000, color = 0xff3040ff, word = "絶 · 无双" },
}

local player_mod

function M.setup(player_module) player_mod = player_module end

function M.reset()
  M.combo, M.combo_t, M.style, M.rank, M.recent, M.callouts, M.small = 0, 0, 0, 1, {}, {}, {}
end

---A hit landed: combo +1 and style points (repeating the same move scores less, variety more).
function M.combo_hit(move, dmg)
  M.combo = M.combo + 1
  M.combo_t = 2.2
  M.best_combo = math.max(M.best_combo, M.combo)
  local repeats = 0
  for _, m in ipairs(M.recent) do if m == move then repeats = repeats + 1 end end
  local variety = repeats == 0 and 1.6 or (repeats == 1 and 1.0 or 0.45)
  table.insert(M.recent, 1, move)
  if #M.recent > 4 then table.remove(M.recent) end
  M.style_bonus(dmg * variety * 1.4)
end

function M.style_bonus(points, label)
  M.style = math.min(1250, M.style + points)
  local new = 1
  for i, r in ipairs(M.RANKS) do if M.style >= r.need then new = i end end
  M.max_rank = math.max(M.max_rank or 1, new)
  if new > M.rank then
    M.rank_pop = 0.35
    if new >= 5 then moon.feel.zoom(0.02) end
  end
  M.rank = new
  if label then table.insert(M.small, { text = label, t = 0 }) end
end

function M.combo_drop()
  M.combo, M.combo_t = 0, 0
  M.style = math.max(0, M.style - 220)
  M.rank = 1
  for i, r in ipairs(M.RANKS) do if M.style >= r.need then M.rank = i end end
end

---Big callout when a contextual move fires.
function M.callout(name, id)
  table.insert(M.callouts, 1, { text = name, id = id, t = 0 })
  if #M.callouts > 3 then table.remove(M.callouts) end
end

function M.callout_small(text)
  table.insert(M.small, { text = text, t = 0 })
end

function M.wave_banner(text, sub)
  M.banner = { text = text, sub = sub, t = 0 }
end

function M.update(dt)
  M.combo_t = M.combo_t - dt
  if M.combo_t <= 0 and M.combo > 0 then M.combo = 0 end
  -- style drains, faster at high ranks
  M.style = math.max(0, M.style - dt * (18 + M.rank * 10) * (M.combo_t > 0 and 0.5 or 1.5))
  local new = 1
  for i, r in ipairs(M.RANKS) do if M.style >= r.need then new = i end end
  M.rank = new
  M.rank_pop = math.max(0, M.rank_pop - dt)
  for _, c in ipairs(M.callouts) do c.t = c.t + dt end
  for i = #M.callouts, 1, -1 do if M.callouts[i].t > 1.1 then table.remove(M.callouts, i) end end
  for _, s in ipairs(M.small) do s.t = s.t + dt end
  for i = #M.small, 1, -1 do if M.small[i].t > 1.4 then table.remove(M.small, i) end end
  if M.banner then
    M.banner.t = M.banner.t + dt
    if M.banner.t > 2.2 then M.banner = nil end
  end
end

-- ---------------------------------------------------------------------------- drawing helpers
local function outlined(text, x, y, size, color, align, width)
  local a = color & 255
  g.print(text, x, y, { size = size, color = color, align = align, width = width, outline = 0x0b0d1800 | math.floor(a * 0.9) })
end
M.outlined = outlined

local function bar(x, y, w, h, k, color, back)
  g.set_color(back or 0x1a1c2cc0)
  g.rect("fill", x - 1, y - 1, w + 2, h + 2)
  g.set_color(color)
  g.rect("fill", x, y, math.max(0, w * k), h)
end

---Bars over enemies (world space).
function M.draw_world_bars(enemies)
  for _, e in ipairs(enemies) do
    if e.alive and e.state ~= "dead" and not e.boss then
      local w = 22
      local x, y = math.floor(e.x - w / 2), math.floor(e.y - e.hh * e.scale - 10)
      bar(x, y, w, 2, e.hp / e.max_hp, 0xe04050ff)
      if e.posture > 0 then
        bar(x, y + 4, w, 1, e.posture / e.max_posture, e.state == "broken" and 0x73eff7ff or 0xffcd75ff)
      end
    end
  end
end

---The move list (Tab): a pause screen covering the whole view. Hi-res text is composited above the
---canvas, so while it is open no other text may be printed (it would show through the panel).
local function draw_moves(p, W, H)
  g.set_color(0x0b0d18e8)
  g.rect("fill", 0, 0, W, H)
  outlined("六式 · 自动触发（乱按也会出）", 18, 12, 12, 0xffe9a0ff)
  outlined("暂停", W - 46, 12, 12, 0x94b0c2ff)
  for i, a in ipairs(player_mod.AUTO) do
    local done = p.triggered[a.id]
    local y = 34 + (i - 1) * 21
    outlined((done and "√ " or "· ") .. a.name, 18, y, 12, done and 0xa7f070ff or 0xf4f4f4ff)
    g.print(a.how, 78, y + 2, { size = 10, color = 0x94b0c2ff, width = W - 96 })
  end
  g.print("J/左键 攻击 · K/右键 重击 · L/Shift 闪避 · 空格 跳 · ↑↓ 方向", 18, H - 46, { size = 10, color = 0x73eff7ff, width = W - 36 })
  g.print("敌人出招时攻击 = 弹刀 · 红光「危」只能闪避", 18, H - 33, { size = 10, color = 0x73eff7ff, width = W - 36 })
  g.print("Tab 继续 · P 特效 · F1 性能 · F3 判定框", 18, H - 18, { size = 10, color = 0x566c86ff, width = W - 36 })
  g.set_color("white")
end

function M.draw(p, boss)
  local W, H = g.dimensions()
  if M.show_moves then return draw_moves(p, W, H) end
  -- player health + qi
  outlined("沈照", 6, 4, 10, 0xf4f4f4ff)
  bar(32, 7, 110, 5, p.hp / p.max_hp, 0x38b764ff)
  local qi_full = p.qi >= 100
  for i = 0, 9 do
    local filled = p.qi >= (i + 1) * 10
    local c = filled and (qi_full and (math.floor(moon.sys.time() * 8) % 2 == 0 and 0xffffffff or 0x73eff7ff) or 0x73eff7ff) or 0x29366fff
    g.set_color(c)
    g.rect("fill", 32 + i * 11, 15, 9, 3)
  end
  if qi_full then outlined("气满 · 攻击释放惊鸿", 32, 20, 10, 0x73eff7ff) end

  -- combo + style rank
  if M.combo > 1 then
    local s = 18 + math.min(10, M.combo // 5)
    outlined(tostring(M.combo), W - 120, 6, s, 0xffffffff, "right", 70)
    outlined("连击", W - 46, 10, 10, 0x94b0c2ff)
  end
  local r = M.RANKS[M.rank]
  if M.style > 20 then
    local pop = 1 + M.rank_pop * 2
    local size = math.floor(22 * pop)
    outlined(r.name, W - 44, 26, size, r.color)
    outlined(r.word, W - 150, 32, 10, r.color, "right", 100)
    local nxt = M.RANKS[M.rank + 1]
    local k = nxt and (M.style - r.need) / (nxt.need - r.need) or 1
    bar(W - 150, 46, 100, 2, k, r.color)
  end

  -- callouts (the six contextual moves)
  for i, c in ipairs(M.callouts) do
    local k = math.min(1, c.t / 0.08)
    local a = c.t > 0.8 and (1 - (c.t - 0.8) / 0.3) or 1
    local x = 10 - (1 - k) * 30
    local y = H - 46 - (i - 1) * 22
    local col = (0xffe9a0ff & 0xffffff00) | math.floor(a * 255)
    outlined(c.text, x, y, i == 1 and 22 or 14, col)
  end
  for i, s in ipairs(M.small) do
    local a = s.t > 1.0 and (1 - (s.t - 1.0) / 0.4) or 1
    outlined(s.text, 0, 58 + (i - 1) * 12, 10, (0xb8f4ffff & 0xffffff00) | math.floor(a * 255), "center", W)
  end

  -- boss bar
  if boss and boss.alive and boss.state ~= "dead" then
    local w = 220
    local x = math.floor((W - w) / 2)
    outlined("梁震 · 长枪" .. (boss.phase2 and " · 怒" or ""), x, H - 26, 10, boss.phase2 and 0xff6b6bff or 0xf4f4f4ff)
    bar(x, H - 14, w, 4, boss.hp / boss.max_hp, 0xb13e53ff)
    bar(x, H - 8, w, 2, boss.posture / boss.max_posture, boss.state == "broken" and 0x73eff7ff or 0xffcd75ff)
  end

  -- wave banner
  if M.banner then
    local b = M.banner
    local a = b.t < 0.2 and b.t / 0.2 or (b.t > 1.8 and (2.2 - b.t) / 0.4 or 1)
    g.set_color(g.rgba(0.05, 0.05, 0.1, 0.55 * a))
    g.rect("fill", 0, H / 2 - 26, W, 44)
    outlined(b.text, 0, H / 2 - 22, 22, (0xffe9a0ff & 0xffffff00) | math.floor(a * 255), "center", W)
    if b.sub then outlined(b.sub, 0, H / 2 + 2, 10, (0xf4f4f4ff & 0xffffff00) | math.floor(a * 255), "center", W) end
  end

  -- move-list hint
  local n = 0
  for _, a in ipairs(player_mod.AUTO) do if p.triggered[a.id] then n = n + 1 end end
  g.print(("六式 %d/6 · Tab 招式表"):format(n), 6, H - 12, { size = 10, color = 0x566c86ff })
  g.set_color("white")
end

return M
