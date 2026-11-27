-- moon.editor — the in-game editor of moon.app games (F2 with conf.debug on).
--
--   Space   pause / run          .  step one tick         [ ]  time slower / faster
--   click   select (in the world), drag to move          Del  delete     Ctrl+Z  undo
--   N       spawn the prefab picked in the palette at the mouse
--
-- Panels: entities of the current world (left), the selected entity's fields (right; numbers with
-- -/+ and the mouse wheel, booleans, strings, nested tables), prefab palette and data tables.
-- "Save level" writes the world's entities back into a Lua level file (levels/<name>.lua: legend
-- prefab cells become an entities list); "Save data" writes an edited data table back to
-- data/<name>.lua. Saving happens through moon.fs.write_game (desktop, unpacked games only).

local M = { open = false, paused = false, scale = 1, step = false, speeds = { 0.25, 0.5, 1, 2 }, speed_i = 3,
  selected = nil, tab = "world", scroll = 0, undo = {}, palette = nil, expanded = {}, data_table = nil, data_row = nil }

local g = moon.gfx
local ui = moon.ui

local function app() return package.loaded["moon.app"] end

local function world()
  local a = app()
  return a and a.running and a.world() or nil
end

local function camera()
  local a = app()
  local inst = a and a.current(true)
  return inst and inst.camera
end

function M.toggle()
  M.open = not M.open
  M.paused = M.open
  if not M.open then ui.transform = nil end
end

---True while the world should not advance (paused and no single step pending).
function M.frozen()
  if not M.open or not M.paused then return false end
  if M.step then
    M.step = false
    return false
  end
  return true
end

function M.time_scale() return M.open and M.speeds[M.speed_i] or 1 end

local function push_undo()
  local w = world()
  if not w then return end
  M.undo[#M.undo + 1] = w:snapshot()
  if #M.undo > 50 then table.remove(M.undo, 1) end
end

local function undo()
  local w = world()
  local snap = table.remove(M.undo)
  if w and snap then
    local id = M.selected and M.selected.id
    w:restore(snap)
    M.selected = id and w:get(id) or nil
  end
end

-- ------------------------------------------------------------------ world interaction

local function mouse_world()
  local mx, my = moon.input.mouse()
  local cam = camera()
  if cam then return cam:to_world(mx, my) end
  return mx, my
end

local function pick(wx, wy)
  local w = world()
  if not w then return nil end
  local best, bd
  for _, e in ipairs(w.entities) do
    if not e._dead then
      local b = e.body
      local hit
      if b then
        local x0, y0 = e.x + (b.ox or -b.w / 2), e.y + (b.oy or -b.h)
        hit = wx >= x0 - 2 and wx <= x0 + b.w + 2 and wy >= y0 - 2 and wy <= y0 + b.h + 2
      end
      local dx, dy = e.x - wx, e.y - 6 - wy
      local d = dx * dx + dy * dy
      if (hit or d < 144) and (not bd or d < bd) then best, bd = e, d end
    end
  end
  return best
end

local function over_panels(mx, my)
  local sw, sh = g.dimensions()
  local s = M.scale
  local px, py = mx / s, my / s
  local vw = sw / s
  return py < 18 or px < 112 or px > vw - 150
end

local function world_input()
  local w = world()
  if not w then return end
  local mx, my = moon.input.mouse()
  local wx, wy = mouse_world()
  if moon.input.mouse_pressed("left") and not over_panels(mx, my) then
    M.selected = pick(wx, wy)
    if M.selected then
      push_undo()
      M.drag = { dx = M.selected.x - wx, dy = M.selected.y - wy }
    end
  end
  if M.drag and M.selected then
    if moon.input.mouse_down("left") then
      local x, y = math.floor(wx + M.drag.dx + 0.5), math.floor(wy + M.drag.dy + 0.5)
      if M.selected.set_pos then M.selected:set_pos(x, y) else M.selected.x, M.selected.y = x, y end
    else
      M.drag = nil
    end
  end
  if M.selected and moon.input.key_pressed("delete") then
    push_undo()
    M.selected:kill()
    M.selected = nil
  end
  if moon.input.key_pressed("n") and M.palette then
    push_undo()
    M.selected = w:spawn(M.palette, { x = math.floor(wx + 0.5), y = math.floor(wy + 0.5) })
  end
end

local function keys()
  local ctrl = moon.input.key_down("left_control") or moon.input.key_down("right_control")
  if moon.input.key_pressed("space") then M.paused = not M.paused end
  if moon.input.key_pressed("period") then M.step = true end
  if moon.input.key_pressed("left_bracket") then M.speed_i = math.max(1, M.speed_i - 1) end
  if moon.input.key_pressed("right_bracket") then M.speed_i = math.min(#M.speeds, M.speed_i + 1) end
  if ctrl and moon.input.key_pressed("z") then undo() end
end

-- ------------------------------------------------------------------ saving

local function level_info()
  local a = app()
  local inst = a and a.current(true)
  return inst and inst.level, inst
end

---Write the world's entities into the current Lua level file. Returns true or false, message.
function M.save_level()
  local lv = level_info()
  local w = world()
  if not (lv and w) then return false, "no level" end
  if not lv.spec or not lv.path then return false, "only Lua levels (levels/*.lua) can be saved" end
  local spec = moon.pack.copy(lv.spec)
  local legend = spec.legend or {}
  local walls = { wall = true, solid = true, oneway = true }
  -- prefab cells leave the map: the entities list holds them now
  if spec.map then
    for i, row in ipairs(spec.map) do
      local out = {}
      for _, code in utf8.codes(row) do
        local ch = utf8.char(code)
        local what = legend[ch]
        out[#out + 1] = (what and not walls[what] and moon.world.prefabs[what]) and " " or ch
      end
      spec.map[i] = table.concat(out)
    end
  end
  local list = {}
  for _, e in ipairs(w:save().entities) do
    local d = { e.prefab, x = e.x, y = e.y }
    local def = moon.world.prefabs[e.prefab] or {}
    for k, v in pairs(e) do
      if k ~= "prefab" and k ~= "x" and k ~= "y" and k ~= "id" and k ~= "cell_x" and k ~= "cell_y"
        and type(v) ~= "table" and def[k] ~= v then d[k] = v end
    end
    list[#list + 1] = d
  end
  spec.entities = list
  local ok, err = moon.fs.write_game(lv.path, moon.luadata.encode(spec, { header = "-- saved by the moon2d editor" }))
  return ok, err or lv.path
end

---Write a data table back to data/<name>.lua.
function M.save_data(name)
  local t = moon.data.tables[name]
  if not t then return false, "no table " .. tostring(name) end
  local rows = {}
  for _, row in pairs(t) do rows[#rows + 1] = row end
  table.sort(rows, function(a, b) return tostring(a.id) < tostring(b.id) end)
  local ok, err = moon.fs.write_game("data/" .. name .. ".lua", moon.luadata.encode(rows, { header = "-- saved by the moon2d editor" }))
  return ok, err or ("data/" .. name .. ".lua")
end

-- ------------------------------------------------------------------ field editor

local function sorted_keys(t)
  local keys = {}
  for k in pairs(t) do
    if type(k) == "string" and k:sub(1, 1) ~= "_" then keys[#keys + 1] = k end
  end
  table.sort(keys)
  return keys
end

local function edit_fields(t, prefix, depth)
  for _, k in ipairs(sorted_keys(t)) do
    local v = t[k]
    local id = prefix .. k
    local label = string.rep("  ", depth) .. k
    if type(v) == "number" then
      ui.row(3)
      ui.label(label)
      local shown = math.type(v) == "integer" and tostring(v) or string.format("%.2f", v)
      local step = math.type(v) == "integer" and 1 or (math.abs(v) >= 10 and 1 or 0.1)
      if moon.input.key_down("left_shift") then step = step * 10 end
      local minus = ui.button("- " .. shown, { id = id .. ":-" })
      local plus = ui.button("+", { id = id .. ":+" })
      if minus or plus then
        push_undo()
        local nv = v + (plus and step or -step)
        if math.type(v) == "integer" then nv = math.floor(nv + 0.5) end
        t[k] = nv
      end
    elseif type(v) == "boolean" then
      local nv = ui.checkbox(label, v, { id = id })
      if nv ~= v then
        push_undo()
        t[k] = nv
      end
    elseif type(v) == "string" then
      local nv = ui.input(label, v, { id = id })
      if nv ~= v then t[k] = nv end
    elseif type(v) == "table" and depth < 3 then
      local open = M.expanded[id]
      if ui.button(label .. (open and "  v" or "  >"), { id = id .. ":open", align = "left" }) then M.expanded[id] = not open end
      if open then edit_fields(v, id .. ".", depth + 1) end
    end
  end
end

-- ------------------------------------------------------------------ drawing

local function toolbar(vw)
  ui.at(0, 0, vw)
  ui.row(7)
  if ui.button(M.paused and "Run (Space)" or "Pause (Space)", { id = "ed:pause" }) then M.paused = not M.paused end
  if ui.button("Step (.)", { id = "ed:step" }) then M.step = true end
  if ui.button(("Speed x%g"):format(M.speeds[M.speed_i]), { id = "ed:speed" }) then M.speed_i = M.speed_i % #M.speeds + 1 end
  if ui.button("Undo", { id = "ed:undo" }) then undo() end
  if ui.button("Save level", { id = "ed:savelv" }) then
    local ok, msg = M.save_level()
    moon.hud.toast((ok and "saved " or "not saved: ") .. tostring(msg))
  end
  if ui.button(M.tab == "world" and "Data tables" or "World", { id = "ed:tab" }) then M.tab = M.tab == "world" and "data" or "world" end
  if ui.button("Close (F2)", { id = "ed:close" }) then M.toggle() end
  ui.end_panel()
end

local function entity_list(vh)
  local w = world()
  ui.panel(0, 18, 112, vh - 18, { id = "ed:ents", title = w and ("Entities " .. #w.entities) or "No world" })
  if w then
    local rows = math.floor((vh - 40) / 12)
    local wheel = select(2, moon.input.wheel())
    if wheel ~= 0 then M.scroll = math.max(0, M.scroll - wheel * 3) end
    M.scroll = math.min(M.scroll, math.max(0, #w.entities - rows))
    for i = M.scroll + 1, math.min(#w.entities, M.scroll + rows) do
      local e = w.entities[i]
      local label = ("%s%s #%d"):format(e == M.selected and "> " or "", e.prefab, e.id)
      if ui.button(label, { id = "ed:e" .. e.id, align = "left" }) then M.selected = e end
    end
  end
  ui.end_panel()
end

local function palette(vw, vh)
  local names = {}
  for name in pairs(moon.world.prefabs) do names[#names + 1] = name end
  table.sort(names)
  ui.panel(vw - 150, vh - 92, 150, 92, { id = "ed:palette", title = "Spawn (N at mouse)" })
  local cols = 2
  for i = 1, #names, cols do
    ui.row(math.min(cols, #names - i + 1))
    for j = i, math.min(i + cols - 1, #names) do
      local n = names[j]
      if ui.button((M.palette == n and "* " or "") .. n, { id = "ed:p:" .. n }) then M.palette = n end
    end
  end
  ui.end_panel()
end

local function inspector(vw, vh)
  ui.panel(vw - 150, 18, 150, vh - 112, { id = "ed:insp", title = M.selected and (M.selected.prefab .. " #" .. M.selected.id) or "Select an entity" })
  local e = M.selected
  if e and not e._dead then
    edit_fields(e, "f:" .. e.id .. ":", 0)
  end
  ui.end_panel()
end

local function data_tables(vw, vh)
  local names = {}
  for name in pairs(moon.data.tables) do names[#names + 1] = name end
  table.sort(names)
  ui.panel(0, 18, 112, vh - 18, { id = "ed:tables", title = "Data" })
  for _, n in ipairs(names) do
    if ui.button((M.data_table == n and "> " or "") .. n, { id = "ed:t:" .. n, align = "left" }) then M.data_table, M.data_row = n, nil end
  end
  if M.data_table then
    ui.separator()
    local rows = moon.data.list(M.data_table)
    for _, r in ipairs(rows) do
      if ui.button("  " .. tostring(r.id), { id = "ed:r:" .. tostring(r.id), align = "left" }) then M.data_row = r.id end
    end
  end
  ui.end_panel()
  ui.panel(vw - 150, 18, 150, vh - 18, { id = "ed:row", title = M.data_row and (M.data_table .. " / " .. tostring(M.data_row)) or "Pick a row" })
  if M.data_table and M.data_row then
    local row = moon.data.find(M.data_table, M.data_row)
    if row then edit_fields(row, "d:" .. M.data_table .. ":" .. tostring(M.data_row) .. ":", 0) end
    if ui.button("Save data/" .. M.data_table .. ".lua", { id = "ed:savedata" }) then
      local ok, msg = M.save_data(M.data_table)
      moon.hud.toast((ok and "saved " or "not saved: ") .. tostring(msg))
    end
  end
  ui.end_panel()
end

---The editor's input (moon.app calls it every tick while it is open).
function M.update()
  if not M.open then return end
  keys()
  if M.tab == "world" then world_input() end
end

---Panels, in the ui layer (moon.app calls it from overlay).
function M.ui()
  if not M.open then return end
  local sw, sh = g.dimensions()
  -- at least ~640 units of room for the panels, whatever the game's resolution
  M.scale = math.min(1, sw / 640)
  local s = M.scale
  local vw, vh = sw / s, sh / s
  g.push()
  g.scale(s)
  ui.transform = { x = 0, y = 0, s = s }
  local saved_pad = ui.theme.padding
  ui.theme.padding = 2
  ui.begin()
  toolbar(vw)
  if M.tab == "world" then
    entity_list(vh)
    inspector(vw, vh)
    palette(vw, vh)
  else
    data_tables(vw, vh)
  end
  ui.finish()
  ui.theme.padding = saved_pad
  ui.transform = nil
  g.pop()
end

---Selection outline in world space (moon.app calls it inside the camera).
function M.draw_world()
  if not M.open then return end
  local e = M.selected
  if not e or e._dead then return end
  g.set_color(0xffcd75ff)
  local b = e.body
  if b then
    g.rect("line", e.x + (b.ox or -b.w / 2) - 1, e.y + (b.oy or -b.h) - 1, b.w + 2, b.h + 2)
  else
    g.rect("line", e.x - 6, e.y - 12, 12, 12)
  end
  g.line(e.x - 3, e.y, e.x + 3, e.y)
  g.line(e.x, e.y - 3, e.x, e.y + 3)
  g.set_color("white")
end

return M
