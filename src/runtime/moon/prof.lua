-- moon.prof — where the frame time goes. F4 (with conf.debug) shows a graph of the last frames
-- (update / draw / overlay) and a table of zones; worlds time their systems by themselves.
--
--   moon.prof.zone("pathfinding", function() ... end)       -- time a function
--   local t = moon.prof.begin("ai"); ...; moon.prof.finish(t)
--   moon.prof.export("trace.json")    -- chrome://tracing / Perfetto file in the save folder
--
-- Zones are measured only while the profiler is on (F4 or moon.prof.enable(true)), so leaving
-- calls in costs one table lookup.

local M = { on = false, frames = {}, max_frames = 120, zones = {}, trace = {}, max_trace = 4000 }

local clock = moon.sys.clock
local cur = nil         -- frame record being filled
local frame_start = 0

function M.enable(on)
  M.on = on ~= false
  if M.on then M.frames, M.zones, M.trace, M.t0 = {}, {}, {}, clock() end
end

function M.toggle() M.enable(not M.on) end

local function add_zone(name, ms, start)
  local z = M.zones[name]
  if not z then
    z = { total = 0, count = 0, avg = 0, max = 0 }
    M.zones[name] = z
  end
  z.total, z.count = z.total + ms, z.count + 1
  z.avg = z.avg + (ms - z.avg) * 0.05
  if ms > z.max then z.max = ms end
  if cur then cur.zones[name] = (cur.zones[name] or 0) + ms end
  if #M.trace < M.max_trace then
    M.trace[#M.trace + 1] = { name = name, ts = (start - (M.t0 or start)) * 1e6, dur = ms * 1000 }
  end
end

function M.begin(name)
  if not M.on then return nil end
  return { name, clock() }
end

function M.finish(t)
  if not t then return end
  local now = clock()
  add_zone(t[1], (now - t[2]) * 1000, t[2])
end

function M.zone(name, fn, ...)
  if not M.on then return fn(...) end
  local t0 = clock()
  local r = table.pack(fn(...))
  add_zone(name, (clock() - t0) * 1000, t0)
  return table.unpack(r, 1, r.n)
end

-- phases, called by moon.boot around its hooks
function M.phase_begin(name)
  if not M.on then return end
  if name == "tick" and not cur then
    frame_start = clock()
    M.t0 = M.t0 or frame_start
    cur = { tick = 0, draw = 0, overlay = 0, zones = {} }
  end
  M["_" .. name] = clock()
end

function M.phase_end(name)
  if not M.on or not M["_" .. name] then return end
  local now = clock()
  local ms = (now - M["_" .. name]) * 1000
  if not cur then cur = { tick = 0, draw = 0, overlay = 0, zones = {} } end
  cur[name] = (cur[name] or 0) + ms
  add_zone(name, ms, M["_" .. name])
  if name == "overlay" then
    -- the engine's own share of the previous frame
    local nt = moon.sys.native_times()
    if nt.prepare > 0 then add_zone("native: input/reload", nt.prepare, now) end
    if nt.present > 0 then add_zone("native: present/vsync", nt.present, now) end
    if nt.after > 0 then add_zone("native: audio/after", nt.after, now) end
    cur.native = nt.prepare + nt.present + nt.after
    cur.total = (now - frame_start) * 1000
    cur.lua_kb = collectgarbage("count")
    M.frames[#M.frames + 1] = cur
    if #M.frames > M.max_frames then table.remove(M.frames, 1) end
    cur = nil
  end
end

---Write the recorded zones as a Chrome trace (open in chrome://tracing or ui.perfetto.dev).
function M.export(name)
  name = name or "trace.json"
  local events = {}
  for _, e in ipairs(M.trace) do
    events[#events + 1] = { name = e.name, ph = "X", ts = math.floor(e.ts), dur = math.max(1, math.floor(e.dur)), pid = 1, tid = 1 }
  end
  local ok, err = moon.fs.write_raw(name, moon.json.encode({ traceEvents = events }))
  if ok then moon.sys.log("info", "profile written to " .. (moon.fs.save_dir() or "") .. "/" .. name) end
  return ok, err
end

---The F4 overlay (window space).
function M.draw()
  if not M.on then return end
  local g = moon.gfx
  local ww, wh = moon.sys.window_size()
  local w, h = 360, 120
  local x, y = ww - w - 10, wh - h - 10
  g.set_color(0x0b0d18d8)
  g.rect("fill", x - 6, y - 150, w + 12, h + 156)
  -- 16.7 ms line
  local scale = h / 33.3
  g.set_color(0x566c86ff)
  g.line(x, y + h - 16.7 * scale, x + w, y + h - 16.7 * scale)
  local bw = w / M.max_frames
  for i, f in ipairs(M.frames) do
    local bx = x + (i - 1) * bw
    local by = y + h
    for _, part in ipairs({ { "tick", 0x38b764ff }, { "draw", 0x41a6f6ff }, { "overlay", 0xffcd75ff } }) do
      local hh = math.min(h, (f[part[1]] or 0) * scale)
      g.set_color(part[2])
      g.rect("fill", bx, by - hh, math.max(1, bw - 0.5), hh)
      by = by - hh
    end
  end
  -- zone table
  local names = {}
  for n in pairs(M.zones) do names[#names + 1] = n end
  table.sort(names, function(a, b) return M.zones[a].avg > M.zones[b].avg end)
  g.set_color(0xf4f4f4ff)
  local last = M.frames[#M.frames]
  g.print(("frame %.2f ms   update %.2f  draw %.2f  overlay %.2f   Lua %.0f KB   (F4)"):format(
    last and last.total or 0, last and last.tick or 0, last and last.draw or 0, last and last.overlay or 0,
    collectgarbage("count")), x, y - 144, { size = 14 })
  for i = 1, math.min(7, #names) do
    local z = M.zones[names[i]]
    g.print(("%-24s avg %6.3f ms   max %6.3f"):format(names[i]:sub(1, 24), z.avg, z.max), x, y - 144 + i * 16, { size = 14 })
  end
  -- counters: sprites and batch breaks, and the current world
  local sprites, switches = g.frame_stats()
  local line = ("sprites %d  tex switches %d"):format(sprites, switches)
  local app = package.loaded["moon.app"]
  local w = app and app.running and app.world and app.world()
  if w then
    line = line .. ("   entities %d  awake %s  drawn %d  props %d"):format(#w.entities,
      w.chunked and tostring(w._n_active) or "all", w.drawn or 0, w.props_drawn or 0)
  end
  g.print(line, x, y - 144 + 8 * 16, { size = 14 })
  g.set_color("white")
end

return M
