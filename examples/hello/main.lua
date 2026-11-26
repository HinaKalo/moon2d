-- The smallest moon2d game: a bouncing square and some text.
local x, y, vx, vy = 40, 40, 90, 60

local pcall_check

function moon.load()
  moon.input.bind("quit", { "key:escape" })
  -- Lua errors use setjmp/longjmp; make sure they are caught on every platform (incl. wasm)
  local ok, err = pcall(function() error("boom") end)
  pcall_check = (not ok and tostring(err):find("boom")) and "pcall ok" or "pcall BROKEN"
  print("hello: " .. pcall_check .. " on " .. moon.sys.platform())
end

function moon.update(dt)
  x, y = x + vx * dt, y + vy * dt
  local w, h = moon.gfx.dimensions()
  if x < 0 or x > w - 16 then vx = -vx end
  if y < 0 or y > h - 16 then vy = -vy end
  if moon.input.pressed("quit") then moon.sys.quit() end
end

function moon.draw()
  moon.gfx.clear(0x1d2b53ff)
  moon.gfx.set_color("#ffcc00")
  moon.gfx.rect("fill", x, y, 16, 16, 3)
  moon.gfx.set_color("white")
  moon.gfx.print("hello, moon2d  你好", 8, 8)
  moon.gfx.print(("fps %d  tick %d  %s  %s"):format(moon.sys.fps(), moon.sys.tick(), pcall_check, moon.sys.platform()), 8, 164)
end
