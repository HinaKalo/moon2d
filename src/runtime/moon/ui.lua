-- moon.ui — immediate-mode UI drawn with moon.gfx, usable with mouse, keyboard and gamepad.
-- Call it from moon.draw (or a scene's draw): widgets draw and return their result in one call.
--
--   function moon.draw()
--     local ui = moon.ui
--     ui.begin()
--     ui.panel(8, 8, 150)                          -- auto height; vertical layout
--       ui.label("Options")
--       if ui.button("Start") then start() end
--       opts.volume = ui.slider("Volume", opts.volume, 0, 1)
--       opts.fullscreen = ui.checkbox("Fullscreen", opts.fullscreen)
--       opts.name = ui.input("Name", opts.name)
--       opts.mode = ui.select("Mode", { "Easy", "Normal", "Hard" }, opts.mode)
--       ui.row(2); ui.button("OK"); ui.button("Cancel")   -- two columns
--     ui.end_panel()
--     ui.finish()
--   end
--
-- Keyboard/gamepad: arrows/d-pad move focus, Enter/Space/A activates, left/right change sliders
-- and selects, Esc/B triggers ui.back(). Widget ids come from their label; pass {id = "..."} when
-- two widgets share a label.

local M = {}

M.theme = {
  font = nil, size = nil,
  padding = 4, spacing = 3, radius = 2,
  panel = 0x1a1c2cf0, panel_border = 0x5d6d9aff,
  widget = 0x333c57ff, hot = 0x41526eff, active = 0x566c86ff, focus = 0xffcd75ff,
  text = 0xf4f4f4ff, dim = 0x94b0c2ff, accent = 0x38b764ff, disabled = 0x566c8680,
  panel_image = nil, panel_slice = 4,     -- optional nine-slice moon.Image for panels
}

local st = {
  focus = nil, active = nil, hot = nil, editing = nil,
  ids = {}, order = {}, prev_order = {}, last_tick = -1, fresh = false,
  mx = 0, my = 0, down = false, pressed = false, released = false,
  nav = { up = false, down = false, left = false, right = false, confirm = false, back = false },
  stack = {}, used_nav = false, caret_t = 0,
}

local g = moon.gfx

local function th() return M.theme end
local function line_h()
  local t = th()
  local _, h = g.text_size("Ag", t.font, t.size)
  return math.floor(h + t.padding * 2 + 0.5)
end

-- Raw queries honor moon.input.consume(): a press the game already handled (e.g. the Esc that
-- opened this menu) is not seen again by the UI in the same tick.
local function any_pressed(keys, pads)
  for _, k in ipairs(keys) do if moon.input.key_pressed(k) or moon.input.key_repeat(k) then return true end end
  for _, b in ipairs(pads) do if moon.input.pad_pressed(b) then return true end end
  return false
end

---Start a UI frame (reads input once per tick so a click is never handled twice).
function M.begin()
  local tick = moon.input.tick()
  st.fresh = tick ~= st.last_tick
  st.last_tick = tick
  st.mx, st.my = moon.input.mouse()
  -- widgets drawn under a scale (g.scale) set M.transform = { x =, y =, s = } to match the mouse
  local tf = M.transform
  if tf then st.mx, st.my = (st.mx - (tf.x or 0)) / tf.s, (st.my - (tf.y or 0)) / tf.s end
  st.down = moon.input.mouse_down("left")
  st.pressed = st.fresh and moon.input.mouse_pressed("left")
  st.released = st.fresh and moon.input.mouse_released("left")
  local nav = st.nav
  if st.fresh then
    local editing = st.editing ~= nil
    nav.up = not editing and any_pressed({ "up" }, { "dpup" })
    nav.down = not editing and any_pressed({ "down", "tab" }, { "dpdown" })
    nav.left = not editing and any_pressed({ "left" }, { "dpleft" })
    nav.right = not editing and any_pressed({ "right" }, { "dpright" })
    nav.confirm = any_pressed({ "enter", "kp_enter" }, { "a" }) or (not editing and moon.input.key_pressed("space"))
    nav.back = any_pressed({ "escape" }, { "b" })
  else
    nav.up, nav.down, nav.left, nav.right, nav.confirm, nav.back = false, false, false, false, false, false
  end
  if nav.up or nav.down or nav.left or nav.right then st.used_nav = true end
  if st.pressed then st.used_nav = false end
  st.prev_order = st.order
  st.order = {}
  st.ids = {}
  st.hot = nil
  st.stack = {}
  st.caret_t = st.caret_t + moon.sys.dt()
  -- move focus between widgets of the previous frame
  local po = st.prev_order
  if #po > 0 and (nav.up or nav.down) then
    local idx = 0
    for i, id in ipairs(po) do if id == st.focus then idx = i end end
    if idx == 0 then idx = nav.down and 0 or 1 end
    idx = nav.down and (idx % #po + 1) or ((idx - 2) % #po + 1)
    st.focus = po[idx]
  elseif #po > 0 and st.focus == nil and st.used_nav then
    st.focus = po[1]
  end
end

---End the UI frame. Returns true if the UI used the mouse this frame (so the game can ignore clicks).
function M.finish()
  if st.released then st.active = nil end
  if st.pressed and st.hot == nil and st.editing then st.editing = nil end
  return st.hot ~= nil or st.active ~= nil
end

---Back/cancel was pressed this tick (Esc or gamepad B) and no text field consumed it.
function M.back() return st.nav.back and st.editing == nil end

---Give keyboard focus to a widget id.
function M.focus(id) st.focus = id end
function M.focused() return st.focus end

-- ------------------------------------------------------------------ layout
local function container() return st.stack[#st.stack] end

local function next_rect(h)
  local c = container()
  if not c then
    -- free layout without a panel: stack from the top-left
    c = { x = 8, y = 8, w = 160, cy = 8, cols = 1, col = 0, row_y = 8, row_h = 0, free = true }
    st.stack[1] = c
  end
  local t = th()
  local cw = c.w / c.cols
  local x = c.x + c.col * cw
  local y = c.cy
  local w = cw - (c.cols > 1 and (c.col < c.cols - 1 and t.spacing or 0) or 0)
  c.row_h = math.max(c.row_h, h)
  c.col = c.col + 1
  if c.col >= c.cols then
    c.cy = c.cy + c.row_h + t.spacing
    c.col, c.row_h, c.cols = 0, 0, c.next_cols or 1
    c.next_cols = nil
  end
  return x, y, w, h
end

---Place the next `n` widgets side by side.
function M.row(n)
  local c = container()
  if not c then return end
  if c.col == 0 then c.cols = n else c.next_cols = n end
end

---Vertical gap.
function M.space(h)
  local c = container()
  if c then c.cy = c.cy + (h or th().spacing * 2) end
end

local function nine_slice(img, x, y, w, h, m)
  local iw, ih = img:size()
  local xs = { 0, m, iw - m, iw }
  local ys = { 0, m, ih - m, ih }
  local dx = { x, x + m, x + w - m, x + w }
  local dy = { y, y + m, y + h - m, y + h }
  for j = 1, 3 do
    for i = 1, 3 do
      local sw, sh = xs[i + 1] - xs[i], ys[j + 1] - ys[j]
      local dw, dh = dx[i + 1] - dx[i], dy[j + 1] - dy[j]
      if sw > 0 and sh > 0 and dw > 0 and dh > 0 then
        g.draw_quad(img, xs[i], ys[j], sw, sh, dx[i], dy[j], 0, dw / sw, dh / sh)
      end
    end
  end
end
M.nine_slice = nine_slice

---Begin a panel at (x, y) with width w; height grows with the content unless h is given.
function M.panel(x, y, w, h, opts)
  opts = opts or {}
  local t = th()
  local p = opts.padding or t.padding * 2
  local c = { x = x + p, y = y + p, w = w - p * 2, cy = y + p, cols = 1, col = 0, row_h = 0, px = x, py = y, pw = w, ph = h, pad = p, title = opts.title }
  -- the background is drawn at end_panel (when the height is known) underneath via a canvas-free trick:
  -- draw now with the remembered height from last frame.
  local key = opts.id or ("panel@" .. x .. "," .. y)
  st.panel_h = st.panel_h or {}
  local hh = h or st.panel_h[key] or (line_h() + p * 2)
  c.key = key
  if t.panel_image then
    g.set_color("white")
    nine_slice(t.panel_image, x, y, w, hh, t.panel_slice)
  else
    g.set_color(t.panel)
    g.rect("fill", x, y, w, hh, t.radius)
    g.set_color(t.panel_border)
    g.rect("line", x + 0.5, y + 0.5, w - 1, hh - 1, t.radius)
  end
  g.set_color("white")
  st.stack[#st.stack + 1] = c
  if opts.title then
    M.label(opts.title, { color = t.dim })
  end
  return c
end

function M.end_panel()
  local c = table.remove(st.stack)
  if not c then return end
  local h = (c.cy - c.py) + c.pad - th().spacing
  st.panel_h = st.panel_h or {}
  st.panel_h[c.key] = c.ph or h
  return h
end

-- ------------------------------------------------------------------ widget plumbing
local function make_id(label, opts)
  local base = (opts and opts.id) or label
  local n = st.ids[base] or 0
  st.ids[base] = n + 1
  if n > 0 then base = base .. "#" .. n end
  return base
end

local function interact(id, x, y, w, h, focusable)
  local over = st.mx >= x and st.my >= y and st.mx < x + w and st.my < y + h
  if focusable ~= false then st.order[#st.order + 1] = id end
  if over then
    st.hot = id
    if st.pressed then
      st.active = id
      st.focus = id
    end
  end
  local clicked = over and st.released and st.active == id
  local focused = st.focus == id
  local activated = clicked or (focused and st.nav.confirm and st.editing == nil)
  return over, clicked, focused, activated
end

local function box(x, y, w, h, over, focused, pressed_look)
  local t = th()
  g.set_color(pressed_look and t.active or (over and t.hot or t.widget))
  g.rect("fill", x, y, w, h, t.radius)
  if focused and (st.used_nav or st.editing) then
    g.set_color(t.focus)
    g.rect("line", x + 0.5, y + 0.5, w - 1, h - 1, t.radius)
  end
end

local function text_at(s, x, y, w, h, align, color)
  local t = th()
  local _, th_ = g.text_size("Ag", t.font, t.size)
  g.print(s, x + t.padding, y + math.floor((h - th_) / 2 + 0.5), { font = t.font, size = t.size, color = color or t.text, align = align, width = w - t.padding * 2 })
end

-- ------------------------------------------------------------------ widgets
function M.label(text, opts)
  opts = opts or {}
  local t = th()
  local c = container()
  local width = c and (c.w / c.cols) or 200
  local lines = g.wrap(tostring(text), width - t.padding * 2, t.font, t.size)
  local _, lh = g.text_size("Ag", t.font, t.size)
  local h = math.max(1, #lines) * lh + t.padding
  local x, y, w = next_rect(h)
  g.print(tostring(text), x + t.padding, y + t.padding / 2, { font = t.font, size = t.size, color = opts.color or t.text, width = w - t.padding * 2, align = opts.align })
end

---Returns true when clicked or activated.
function M.button(text, opts)
  opts = opts or {}
  local id = make_id(text, opts)
  local x, y, w, h = next_rect(opts.h or line_h())
  if opts.disabled then
    g.set_color(th().disabled)
    g.rect("fill", x, y, w, h, th().radius)
    text_at(text, x, y, w, h, "center", th().dim)
    return false
  end
  local over, _, focused, activated = interact(id, x, y, w, h)
  box(x, y, w, h, over, focused, st.active == id and st.down)
  text_at(text, x, y, w, h, opts.align or "center")
  return activated
end

function M.checkbox(text, value, opts)
  local id = make_id(text, opts)
  local x, y, w, h = next_rect(line_h())
  local over, _, focused, activated = interact(id, x, y, w, h)
  box(x, y, w, h, over, focused)
  local t = th()
  local s = h - t.padding * 2
  g.set_color(t.panel)
  g.rect("fill", x + t.padding, y + t.padding, s, s, 1)
  if value then
    g.set_color(t.accent)
    g.rect("fill", x + t.padding + 2, y + t.padding + 2, s - 4, s - 4, 1)
  end
  text_at(text, x + s + t.padding, y, w - s - t.padding, h, "left")
  if activated then return not value end
  return value
end

---Horizontal slider. opts.step snaps values; returns the (possibly changed) value.
function M.slider(text, value, lo, hi, opts)
  opts = opts or {}
  local id = make_id(text, opts)
  local x, y, w, h = next_rect(line_h())
  local over, _, focused = interact(id, x, y, w, h)
  local step = opts.step or (hi - lo) / 20
  if st.active == id and st.down then
    local p = math.max(0, math.min(1, (st.mx - x) / w))
    value = lo + (hi - lo) * p
    if opts.step then value = lo + math.floor((value - lo) / opts.step + 0.5) * opts.step end
  elseif focused then
    if st.nav.left then value = math.max(lo, value - step) end
    if st.nav.right then value = math.min(hi, value + step) end
  end
  box(x, y, w, h, over, focused)
  local t = th()
  local p = (value - lo) / (hi - lo)
  g.set_color(t.accent)
  g.rect("fill", x + 1, y + 1, math.max(0, (w - 2) * p), h - 2, t.radius)
  -- opts.format: a string.format pattern, or a function(value) -> text
  local fmt = opts.format or (opts.step and opts.step >= 1 and "%d" or "%.2f")
  local shown = type(fmt) == "function" and fmt(value) or string.format(fmt, value)
  text_at(text .. ": " .. shown, x, y, w, h, "center")
  return value
end

---Pick one of `options` (list of strings); returns the selected index. Left/right or click cycles.
function M.select(text, options, index, opts)
  local id = make_id(text, opts)
  index = index or 1
  local x, y, w, h = next_rect(line_h())
  local over, clicked, focused, activated = interact(id, x, y, w, h)
  if #options > 0 then
    if clicked then
      if st.mx < x + w / 2 then index = (index - 2) % #options + 1 else index = index % #options + 1 end
    elseif focused and (st.nav.right or (activated and not clicked)) then
      index = index % #options + 1
    elseif focused and st.nav.left then
      index = (index - 2) % #options + 1
    end
  end
  box(x, y, w, h, over, focused)
  text_at("< " .. text .. ": " .. tostring(options[index] or "") .. " >", x, y, w, h, "center")
  return index
end

---Single-line text field. Click or Enter to edit, Enter/Esc to finish. Returns the text.
function M.input(text, value, opts)
  opts = opts or {}
  value = value or ""
  local id = make_id(text, opts)
  local x, y, w, h = next_rect(line_h())
  local over, clicked, focused, activated = interact(id, x, y, w, h)
  local t = th()
  if st.editing == id then
    local typed = moon.input.text()
    if typed ~= "" then
      value = value .. typed
      if opts.max then
        local n = utf8.len(value) or #value
        if n > opts.max then value = value:sub(1, utf8.offset(value, opts.max + 1) - 1) end
      end
    end
    if st.fresh and moon.input.key_repeat("backspace") and #value > 0 then
      local off = utf8.offset(value, -1) or #value
      value = value:sub(1, off - 1)
    end
    if st.fresh and (moon.input.key_pressed("enter") or moon.input.key_pressed("escape")) then
      st.editing = nil
    end
  elseif activated or clicked then
    st.editing = id
    st.focus = id
    moon.input.text() -- discard text typed before editing began
  end
  box(x, y, w, h, over, focused or st.editing == id)
  local shown = value
  if value == "" and st.editing ~= id then
    text_at(opts.placeholder or text, x, y, w, h, "left", t.dim)
  else
    if st.editing == id and math.floor(st.caret_t * 2) % 2 == 0 then shown = shown .. "|" end
    text_at(shown, x, y, w, h, "left")
  end
  return value
end

---Progress bar (0..1).
function M.progress(value, opts)
  opts = opts or {}
  local t = th()
  local x, y, w, h = next_rect(opts.h or math.floor(line_h() / 2))
  g.set_color(t.widget)
  g.rect("fill", x, y, w, h, t.radius)
  g.set_color(opts.color or t.accent)
  g.rect("fill", x, y, w * math.max(0, math.min(1, value)), h, t.radius)
  if opts.text then text_at(opts.text, x, y, w, h, "center") end
  g.set_color("white")
end

---An image (optionally a quad {x,y,w,h}) scaled to fit the row height; returns true when clicked.
function M.image(img, opts)
  opts = opts or {}
  local q = opts.quad
  local iw, ih = img:size()
  local sw, sh = q and q[3] or iw, q and q[4] or ih
  local s = opts.scale or 1
  local x, y, w, h = next_rect(sh * s)
  local id = make_id(opts.id or ("img" .. tostring(img)), opts)
  local _, _, _, activated = interact(id, x, y, w, h, opts.focusable or false)
  g.set_color("white")
  local ox = x + (w - sw * s) / 2
  if q then g.draw_quad(img, q[1], q[2], q[3], q[4], ox, y, 0, s) else g.draw(img, ox, y, 0, s) end
  return activated
end

---Thin separator line.
function M.separator()
  local t = th()
  local x, y, w = next_rect(t.spacing * 2)
  g.set_color(t.panel_border)
  g.line(x, y + t.spacing, x + w, y + t.spacing)
  g.set_color("white")
end

---A vertical list of buttons; returns the clicked index (or nil).
function M.menu(items, opts)
  local picked
  for i, label in ipairs(items) do
    if M.button(label, { id = (opts and opts.id or "menu") .. ":" .. i, align = opts and opts.align }) then picked = i end
  end
  return picked
end

---Remaining widgets are laid out at absolute positions: ui.at(x, y, w) ... ui.end_panel().
function M.at(x, y, w)
  st.stack[#st.stack + 1] = { x = x, y = y, w = w or 120, cy = y, cols = 1, col = 0, row_h = 0, px = x, py = y, pad = 0, key = "at" .. x .. "," .. y, ph = 0 }
end

return M
