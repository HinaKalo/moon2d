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

return M
