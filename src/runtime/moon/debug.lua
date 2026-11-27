-- moon.debug — development overlay, drawn in window space on top of the game.
--   F1  stats (fps, frame time, ticks, Lua memory, watches)
--   `   console: run Lua (`= expr` prints a value), log output, history with up/down
--   F3  debug shapes: physics worlds registered with moon.debug.world(w, cam)
--   F5  reload Lua      F12 screenshot (save directory)
-- Disable with `debug = false` in conf.lua.

local inspect = require("moon.inspect")

local M = {
  show_stats = false, console_open = false, show_shapes = false,
  watches = {}, worlds = {}, history = {}, hist_i = 0, line = "", scroll = 0,
  last_tick = -1, frame_ms = 0, frame_ms_avg = 0,
}

---Show a value in the stats panel: watch("player", function() return p.x .. "," .. p.y end) or a table.
function M.watch(name, value) M.watches[name] = value end
function M.unwatch(name) M.watches[name] = nil end

---Register a physics world for the F3 shape view (cam: optional moon.camera used to draw the world).
function M.world(w, cam)
  for _, e in ipairs(M.worlds) do
    if e.world == w then
      e.cam = cam
      return
    end
  end
  M.worlds[#M.worlds + 1] = { world = w, cam = cam }
end

---Stop drawing a world registered with M.world.
function M.unworld(w)
  for i, e in ipairs(M.worlds) do
    if e.world == w then
      table.remove(M.worlds, i)
      return
    end
  end
end

local function key(k) return moon.input.key_pressed(k) end

local function run_console(code)
  M.history[#M.history + 1] = code
  M.hist_i = #M.history + 1
  print("> " .. code)
  local src = code
  if src:sub(1, 1) == "=" then src = "return " .. src:sub(2) end
  local fn, err = load(src, "=console", "t")
  if not fn then
    fn = load("return " .. code, "=console", "t")
    if not fn then
      moon.sys.log("err", err)
      return
    end
  end
  local res = table.pack(xpcall(fn, debug.traceback))
  if not res[1] then
    moon.sys.log("err", tostring(res[2]))
    return
  end
  if res.n > 1 then
    local parts = {}
    for i = 2, res.n do parts[#parts + 1] = inspect(res[i], { depth = 3 }) end
    print(table.concat(parts, "\t"))
  end
end

local function handle_input()
  local tick = moon.input.tick()
  local fresh = tick ~= M.last_tick
  M.last_tick = tick
  if not fresh then return end
  if key("f1") then M.show_stats = not M.show_stats end
  if key("grave") then
    M.console_open = not M.console_open
    moon.input.text() -- drop the ` character
  end
  if key("f3") then M.show_shapes = not M.show_shapes end
  if key("f2") and package.loaded["moon.app"] and moon.app.running then require("moon.editor").toggle() end
  if key("f4") then
    local prof = require("moon.prof")
    if moon.input.key_down("left_shift") then prof.export() else prof.toggle() end
  end
  if key("f5") then moon.sys.reload() end
  if key("f12") then moon.gfx.screenshot(("screenshot-%d.png"):format(os.time())) end
  if M.console_open then
    local typed = moon.input.text()
    if typed ~= "" then M.line = M.line .. typed:gsub("`", "") end
    if moon.input.key_repeat("backspace") and #M.line > 0 then
      M.line = M.line:sub(1, (utf8.offset(M.line, -1) or #M.line) - 1)
    end
    if key("enter") and M.line ~= "" then
      run_console(M.line)
      M.line = ""
    end
    if key("up") and #M.history > 0 then
      M.hist_i = math.max(1, M.hist_i - 1)
      M.line = M.history[M.hist_i] or ""
    end
    if key("down") and #M.history > 0 then
      M.hist_i = math.min(#M.history + 1, M.hist_i + 1)
      M.line = M.history[M.hist_i] or ""
    end
    if key("pageup") then M.scroll = M.scroll + 5 end
    if key("pagedown") then M.scroll = math.max(0, M.scroll - 5) end
  end
end

local function panel(x, y, w, h)
  local g = moon.gfx
  g.set_color(0x000000c0)
  g.rect("fill", x, y, w, h)
end

local level_colors = { debug = 0x94b0c2ff, info = 0xf4f4f4ff, warn = 0xffcd75ff, err = 0xff6b6bff }

function M.overlay()
  handle_input()
  local g = moon.gfx
  local ww, wh = moon.sys.window_size()
  local dt = moon.sys.dt()
  M.frame_ms = dt * 1000
  M.frame_ms_avg = M.frame_ms_avg + (M.frame_ms - M.frame_ms_avg) * 0.05

  if M.show_shapes and #M.worlds > 0 then
    local vx, vy, sx, sy = g.view()
    for _, e in ipairs(M.worlds) do
      g.push()
      g.translate(vx, vy)
      g.scale(sx, sy)
      if e.cam then e.cam:attach() end
      e.world:debug_draw()
      if e.cam then e.cam:detach() end
      g.pop()
    end
  end

  local size = 16
  if M.show_stats then
    local lines = {
      ("fps %d   frame %.1f ms (avg %.1f)"):format(moon.sys.fps(), M.frame_ms, M.frame_ms_avg),
      ("tick %d   time %.2f s   alpha %.2f"):format(moon.sys.tick(), moon.sys.time(), moon.sys.alpha()),
      ("lua %.0f KiB   window %dx%d   game %dx%d"):format(moon.sys.memory(), ww, wh, g.width(), g.height()),
    }
    local names = {}
    for k in pairs(M.watches) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do
      local v = M.watches[k]
      if type(v) == "function" then
        local ok, r = pcall(v)
        v = ok and r or ("error: " .. tostring(r))
      end
      lines[#lines + 1] = k .. ": " .. (type(v) == "table" and inspect(v, { depth = 1, width = 1000 }) or tostring(v))
    end
    panel(4, 4, 460, #lines * (size + 2) + 8)
    for i, l in ipairs(lines) do
      g.print(l, 10, 8 + (i - 1) * (size + 2), { size = size, color = "white" })
    end
  end

  if M.console_open then
    local h = math.floor(wh * 0.45)
    panel(0, wh - h, ww, h)
    local lh = size + 2
    local rows = math.floor((h - lh - 12) / lh)
    local log = moon.sys.log_lines(rows + M.scroll)
    local first = math.max(1, #log - rows - M.scroll + 1)
    local y = wh - h + 4
    for i = first, math.min(#log, first + rows - 1) do
      local e = log[i]
      g.print(e.text, 8, y, { size = size, color = level_colors[e.level] or 0xffffffff })
      y = y + lh
    end
    local caret = (math.floor(moon.sys.time() * 2) % 2 == 0) and "_" or " "
    g.set_color(0x202840ff)
    g.rect("fill", 0, wh - lh - 6, ww, lh + 6)
    g.print("> " .. M.line .. caret, 8, wh - lh - 2, { size = size, color = 0xffcd75ff })
    g.set_color("white")
  end
end

return M
