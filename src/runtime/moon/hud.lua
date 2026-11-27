-- moon.hud — screen-space HUD pieces: bars, anchored text, toasts, a message log and banners.
-- Draw calls go in a scene's hud(self) (moon.app) or your draw; messages time out on their own
-- (moon.app ticks them; otherwise call moon.hud.update(dt)).
--
--   moon.hud.bar(8, 8, 60, 6, p.health.hp, p.health.max, { color = 0xe04040ff })
--   moon.hud.world_bar(enemy, cam, { w = 16 })           -- small bar above an entity
--   moon.hud.text("Score " .. score, "top-right")          -- anchors: top-left ... bottom-right, center
--   moon.hud.toast("Saved")                                -- fades out
--   moon.hud.log("Slime takes 3")                          -- last few lines, bottom-left
--   moon.hud.banner("Stage 2", "The bamboo grove")         -- big centered title, then fades
--   moon.hud.cooldown(x, y, 16, frac, { icon = "icons.fire" })   -- kit widgets: inventory grid,
--   moon.hud.inventory(inv, x, y), moon.hud.tooltip(text, x, y),     -- tooltip, minimap,
--   moon.hud.minimap(level, world, x, y, w, h), moon.hud.quests(log, x, y)   -- quest tracker

local M = { toasts = {}, lines = {}, banners = {}, max_lines = 4 }

M.style = {
  back = 0x00000099, fill = 0x38b764ff, border = nil, text = 0xf4f4f4ff, outline = 0x0b0d18ff,
  toast_back = 0x1a1c2ce0, margin = 6, size = nil,
}

local g = moon.gfx

local function with_alpha(c, a)
  local base = c & 0xffffff00
  return base | math.floor((c & 0xff) * math.max(0, math.min(1, a)) + 0.5)
end
M.with_alpha = with_alpha

---A horizontal bar (value/max). opts: color, back, border, label (drawn inside), round.
function M.bar(x, y, w, h, value, max, opts)
  opts = opts or {}
  local p = (max and max > 0) and math.max(0, math.min(1, value / max)) or 0
  g.set_color(opts.back or M.style.back)
  g.rect("fill", x, y, w, h)
  g.set_color(opts.color or M.style.fill)
  g.rect("fill", x, y, math.floor(w * p + 0.5), h)
  local border = opts.border or M.style.border
  if border then
    g.set_color(border)
    g.rect("line", x, y, w, h)
  end
  if opts.label then
    g.set_color(opts.text or M.style.text)
    g.print(opts.label, x, y + (h - (opts.size or M.style.size or 8)) / 2, { width = w, align = "center", size = opts.size or M.style.size, outline = M.style.outline })
  end
  g.set_color("white")
end

---A small bar above an entity with a health component (world coordinates through `cam`, or none).
function M.world_bar(e, cam, opts)
  opts = opts or {}
  local h = e.health
  if not h then return end
  if opts.hide_full ~= false and h.hp >= (h.max or h.hp) then return end
  local x, y = e.x, e.y - (opts.lift or (e.body and e.body.h or 16) + 4)
  if cam then x, y = cam:to_screen(x, y) end
  local w = opts.w or 16
  M.bar(math.floor(x - w / 2), math.floor(y), w, opts.h or 2, h.hp, h.max or h.hp, opts)
end

local anchors = {
  ["top-left"] = { 0, 0 }, top = { 0.5, 0 }, ["top-right"] = { 1, 0 },
  left = { 0, 0.5 }, center = { 0.5, 0.5 }, right = { 1, 0.5 },
  ["bottom-left"] = { 0, 1 }, bottom = { 0.5, 1 }, ["bottom-right"] = { 1, 1 },
}

---Text at an anchor of the screen. opts: size, color, margin, dx, dy, outline (color or false).
function M.text(s, anchor, opts)
  opts = opts or {}
  local a = anchors[anchor or "top-left"] or anchors["top-left"]
  local sw, sh = g.dimensions()
  local tw, th = g.text_size(s, nil, opts.size or M.style.size)
  local m = opts.margin or M.style.margin
  local x = math.floor(m + (sw - 2 * m - tw) * a[1] + (opts.dx or 0) + 0.5)
  local y = math.floor(m + (sh - 2 * m - th) * a[2] + (opts.dy or 0) + 0.5)
  g.set_color(opts.color or M.style.text)
  local outline = opts.outline
  if outline == nil then outline = M.style.outline end
  g.print(s, x, y, { size = opts.size or M.style.size, outline = outline or nil })
  g.set_color("white")
  return x, y, tw, th
end

---Text centered horizontally at y.
function M.center(s, y, opts)
  opts = opts or {}
  local sw = g.dimensions()
  g.set_color(opts.color or M.style.text)
  local outline = opts.outline
  if outline == nil then outline = M.style.outline end
  g.print(s, 0, y, { width = sw, align = "center", size = opts.size or M.style.size, outline = outline or nil })
  g.set_color("white")
end

---A short message near the bottom that fades out (life in seconds, default 2).
function M.toast(text, opts)
  opts = opts or {}
  M.toasts[#M.toasts + 1] = { text = text, t = 0, life = opts.life or 2, color = opts.color }
  while #M.toasts > 3 do table.remove(M.toasts, 1) end
end

---Append a line to the message log (keeps the last max_lines).
function M.log(text, opts)
  opts = opts or {}
  M.lines[#M.lines + 1] = { text = text, t = 0, life = opts.life or 6, color = opts.color }
  while #M.lines > M.max_lines do table.remove(M.lines, 1) end
end

---A big centered title with an optional subtitle (life seconds, default 2.2).
function M.banner(title, subtitle, opts)
  opts = opts or {}
  M.banners = { { title = title, sub = subtitle, t = 0, life = opts.life or 2.2, color = opts.color } }
end

function M.update(dt)
  for _, list in ipairs({ M.toasts, M.lines, M.banners }) do
    for i = #list, 1, -1 do
      local m = list[i]
      m.t = m.t + dt
      if m.t >= m.life then table.remove(list, i) end
    end
  end
end

local function fade(m)
  local fade_in = math.min(1, m.t / 0.15)
  local fade_out = math.min(1, (m.life - m.t) / 0.4)
  return math.max(0, math.min(fade_in, fade_out))
end

---Draw toasts, log and banners (moon.app does this after the scene's hud).
function M.draw_messages()
  local sw, sh = g.dimensions()
  local size = M.style.size
  local _, lh = g.text_size("Ag", nil, size)
  -- log, bottom-left
  for i, m in ipairs(M.lines) do
    local a = fade(m)
    g.set_color(with_alpha(m.color or M.style.text, a))
    g.print(m.text, M.style.margin, sh - M.style.margin - (#M.lines - i + 1) * (lh + 1), { size = size, outline = with_alpha(M.style.outline, a) })
  end
  -- toasts, bottom-center, stacked upwards
  for i, m in ipairs(M.toasts) do
    local a = fade(m)
    local tw = g.text_size(m.text, nil, size)
    local x = math.floor((sw - tw) / 2)
    local y = math.floor(sh * 0.78 - (#M.toasts - i) * (lh + 6))
    g.set_color(with_alpha(M.style.toast_back, a))
    g.rect("fill", x - 6, y - 3, tw + 12, lh + 6)
    g.set_color(with_alpha(m.color or M.style.text, a))
    g.print(m.text, x, y, { size = size })
  end
  -- banner
  local b = M.banners[1]
  if b then
    local a = fade(b)
    local big = (size or 10) * 2
    local _, bh = g.text_size("Ag", nil, big)
    local y = math.floor(sh * 0.32)
    g.set_color(with_alpha(0x00000000 | 0x80, a))
    g.rect("fill", 0, y - 6, sw, bh + (b.sub and lh + 4 or 0) + 12)
    g.set_color(with_alpha(b.color or M.style.text, a))
    g.print(b.title, 0, y, { width = sw, align = "center", size = big, outline = with_alpha(M.style.outline, a) })
    if b.sub then
      g.set_color(with_alpha(0xc0c8d8ff, a))
      g.print(b.sub, 0, y + bh + 4, { width = sw, align = "center", size = size })
    end
  end
  g.set_color("white")
end

function M.clear()
  M.toasts, M.lines, M.banners = {}, {}, {}
end

-- ------------------------------------------------------------------ kit widgets

---A square ability icon with the cooldown shaded from the top (frac = 0..1 of the cooldown passed,
---as moon.kit.abilities.remaining returns). opts: icon (assets key), label, color, charges.
function M.cooldown(x, y, size, frac, opts)
  opts = opts or {}
  g.set_color(M.style.back)
  g.rect("fill", x, y, size, size)
  if opts.icon then
    local img = moon.assets.image(opts.icon)
    local iw, ih = img:size()
    g.set_color("white")
    g.draw(img, x, y, 0, size / iw, size / ih)
  else
    g.set_color(opts.color or M.style.fill)
    g.rect("fill", x + 2, y + 2, size - 4, size - 4)
  end
  if frac < 1 then
    g.set_color(0x000000a0)
    g.rect("fill", x, y, size, math.floor(size * (1 - frac) + 0.5))
  end
  g.set_color(frac >= 1 and 0xf4f4f4ff or 0x566c86ff)
  g.rect("line", x, y, size, size)
  if opts.label then
    g.set_color(M.style.text)
    g.print(opts.label, x, y + size - (M.style.size or 8) - 1, { width = size, align = "center", size = M.style.size, outline = M.style.outline })
  end
  if opts.charges then
    g.set_color(M.style.text)
    g.print(tostring(opts.charges), x + 2, y + 1, { size = M.style.size, outline = M.style.outline })
  end
  g.set_color("white")
end

---Draw a moon.kit.inventory as a grid. opts: cols (5), cell (18), gap (2), selected (slot),
---icon_of(id) -> assets key (default: the item's icon field). Returns the slot under the mouse.
function M.inventory(inv, x, y, opts)
  opts = opts or {}
  local cols, cell, gap = opts.cols or 5, opts.cell or 18, opts.gap or 2
  local mx, my = moon.input.mouse()
  local hover
  for i = 1, inv.size do
    local cx = x + ((i - 1) % cols) * (cell + gap)
    local cy = y + math.floor((i - 1) / cols) * (cell + gap)
    g.set_color(i == opts.selected and 0xffcd75ff or M.style.back)
    g.rect("fill", cx, cy, cell, cell)
    local s = inv.slots[i]
    if s then
      local d = moon.data.find("items", s.id)
      local key = opts.icon_of and opts.icon_of(s.id) or (d and d.icon)
      if key and moon.assets.has(key, "image") then
        local img = moon.assets.image(key)
        local iw, ih = img:size()
        local k = (cell - 2) / math.max(iw, ih)
        g.set_color("white")
        g.draw(img, cx + cell / 2, cy + cell / 2, 0, k, k, iw / 2, ih / 2)
      else
        g.set_color(M.style.text)
        g.print((d and d.name or s.id):sub(1, 2), cx + 2, cy + 2, { size = M.style.size })
      end
      if s.n > 1 then
        g.set_color(M.style.text)
        g.print(tostring(s.n), cx, cy + cell - (M.style.size or 8), { width = cell - 1, align = "right", size = M.style.size, outline = M.style.outline })
      end
    end
    if mx >= cx and my >= cy and mx < cx + cell and my < cy + cell then hover = i end
  end
  g.set_color("white")
  return hover
end

---A text box near (x, y) that stays on screen (item descriptions, stat breakdowns).
function M.tooltip(text, x, y, opts)
  opts = opts or {}
  local sw, sh = g.dimensions()
  local w = opts.width or 110
  local h = g.print(text, -9999, -9999, { width = w - 8, size = M.style.size }) + 6
  local tx = math.min(x + 8, sw - w - 2)
  local ty = math.min(y + 8, sh - h - 2)
  g.set_color(M.style.toast_back)
  g.rect("fill", tx, ty, w, h)
  g.set_color(0x5d6d9aff)
  g.rect("line", tx, ty, w, h)
  g.set_color(M.style.text)
  g.print(text, tx + 4, ty + 3, { width = w - 8, size = M.style.size })
  g.set_color("white")
end

---A minimap of a moon.level's collision cells with entity dots. opts: colors = { tag = color },
---default dot color, wall color, back color.
function M.minimap(level, world, x, y, w, h, opts)
  opts = opts or {}
  local c = level.collision
  g.set_color(opts.back or 0x0b0d18c0)
  g.rect("fill", x, y, w, h)
  if c then
    local sx, sy = w / (c.cols * c.size), h / (c.rows * c.size)
    g.set_color(opts.wall or 0x5d6d9aff)
    local cw, ch = math.max(1, c.size * sx), math.max(1, c.size * sy)
    for cy = 0, c.rows - 1 do
      for cx = 0, c.cols - 1 do
        if c.cells[cy * c.cols + cx + 1] ~= 0 then g.rect("fill", x + cx * c.size * sx, y + cy * c.size * sy, cw, ch) end
      end
    end
    if world then
      local colors = opts.colors or { player = 0xffcd75ff, enemy = 0xe04040ff }
      for _, e in ipairs(world.entities) do
        local col = opts.dot
        for tag, cc in pairs(colors) do if e:is(tag) then col = cc end end
        if col then
          g.set_color(col)
          g.rect("fill", x + e.x * sx - 1, y + e.y * sy - 2, 2, 2)
        end
      end
    end
  end
  g.set_color(0x5d6d9aff)
  g.rect("line", x, y, w, h)
  g.set_color("white")
end

---The tracked quest of a moon.kit.quests log: title and objectives with progress.
function M.quests(log, x, y, opts)
  opts = opts or {}
  local id = log.tracked
  if not id then return end
  local q = require("moon.kit.quests")
  local d = q.def(id)
  local _, lh = g.text_size("Ag", nil, M.style.size)
  g.set_color(0xffcd75ff)
  g.print((d.title_key and moon.locale.t(d.title_key)) or d.title or id, x, y, { size = M.style.size, outline = M.style.outline })
  local cy = y + lh + 2
  for _, row in ipairs(q.progress(log, id)) do
    g.set_color(row.done and 0x94b0c2ff or (row.current and M.style.text or 0x566c86ff))
    local mark = row.done and "✓ " or "· "
    local count = row.need > 1 and (" %d/%d"):format(row.have, row.need) or ""
    g.print(mark .. row.text .. count, x + 2, cy, { size = M.style.size, outline = M.style.outline })
    cy = cy + lh + 1
  end
  g.set_color("white")
end

return M
