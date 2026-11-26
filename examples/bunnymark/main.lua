-- bunnymark — sprite throughput benchmark.
--   moon2d examples/bunnymark -- 100000      start with 100k bunnies
-- Click / hold space to add 2000 more. The bunnies are simulated in Lua and drawn through one
-- moon.gfx.batch (positions updated with batch:set, drawn in a single call from Zig).
local g = moon.gfx
local W, H
local xs, ys, vxs, vys = {}, {}, {}, {}
local n = 0
local batch, bunny
local fps_avg, ms_update, ms_draw = 0, 0, 0

local function add(count)
  for _ = 1, count do
    n = n + 1
    xs[n], ys[n] = math.random() * (W - 32), math.random() * (H - 32)
    vxs[n], vys[n] = (math.random() - 0.5) * 400, (math.random() - 0.5) * 400
    batch:color(g.hsl(math.random(), 0.7, 0.7))
    batch:add(xs[n], ys[n])
  end
end

function moon.load(args)
  W, H = g.dimensions()
  moon.sys.set_tick_rate(0)              -- one variable update per frame for the benchmark
  bunny = g.new_image(26, 37, function(x, y)
    local ear = (x > 4 and x < 9 or x > 16 and x < 21) and y < 14
    local body = ((x - 13) ^ 2) / 120 + ((y - 24) ^ 2) / 150 < 1
    if body or ear then return (y > 18 and y < 22 and (x == 9 or x == 16)) and 0x1a1c2cff or 0xffffffff end
    return 0
  end)
  batch = g.batch(bunny)
  add(tonumber(args[1]) or 10000)
  moon.input.bind("add", { "space", "mouse:left", "pad:a" })
end

function moon.update(dt)
  local t0 = moon.sys.clock()
  if moon.input.down("add") then add(2000) end
  local w, h = W - 26, H - 37
  local gravity = 600 * dt
  for i = 1, n do
    local x, y = xs[i] + vxs[i] * dt, ys[i] + vys[i] * dt
    local vy = vys[i] + gravity
    if x < 0 then x, vxs[i] = 0, -vxs[i] elseif x > w then x, vxs[i] = w, -vxs[i] end
    if y > h then
      y, vy = h, -vy * 0.85
      if math.random() < 0.5 then vy = vy - math.random() * 300 end
    elseif y < 0 then
      y, vy = 0, 0
    end
    xs[i], ys[i], vys[i] = x, y, vy
    batch:set(i, x, y)
  end
  ms_update = ms_update + ((moon.sys.clock() - t0) * 1000 - ms_update) * 0.05
end

function moon.draw()
  local t0 = moon.sys.clock()
  g.clear(0x29366fff)
  batch:draw()
  ms_draw = ms_draw + ((moon.sys.clock() - t0) * 1000 - ms_draw) * 0.05
  fps_avg = fps_avg + (moon.sys.fps() - fps_avg) * 0.05
  g.set_color(0x000000c0)
  g.rect("fill", 0, 0, 520, 28)
  g.set_color("white")
  g.print(("bunnies %d   fps %d   lua update %.1f ms   draw submit %.1f ms"):format(n, math.floor(fps_avg + 0.5), ms_update, ms_draw), 8, 4, { size = 20 })
end

function moon.quit()
  print(("bunnymark: %d bunnies, avg fps %.0f, update %.2f ms, draw %.2f ms"):format(n, fps_avg, ms_update, ms_draw))
end
