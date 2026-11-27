-- The level: LDtk tiles and entities (moon.level makes Player/Coin/Slime/Goal into prefabs), a
-- parallax sky, spikes from the IntGrid, particles and the HUD.
local g = moon.gfx

moon.effects.emitter("dust", { life = { 0.2, 0.45 }, speed = { 10, 40 }, angle = -math.pi / 2, spread = math.pi, gravity = { 0, 80 }, size = { 3, 0 }, colors = { 0xf4f4f4ff, 0x94b0c200 } })
moon.effects.emitter("sparkle", { life = { 0.3, 0.6 }, speed = { 30, 90 }, spread = math.pi * 2, gravity = { 0, 120 }, size = { 3, 1 }, colors = { 0xffcd75ff, 0xef7d57ff, 0xb13e5300 }, blend = "add" })

local function draw_sky(cam_x, cam_y)
  local w, h = g.dimensions()
  g.gradient(0, 0, w, h, 0x29366fff, 0x73eff7ff)
  for _, l in ipairs({ { 0.2, 0x3b5dc9ff, 110, 26 }, { 0.5, 0x257179ff, 135, 18 } }) do
    local par, col, base, amp = l[1], l[2], l[3], l[4]
    g.set_color(col)
    local off = -(cam_x * par) % 64
    for x = -64, w + 64, 4 do
      local wx = x - off + cam_x * par
      local y = base + math.sin(wx * 0.03) * amp * 0.5 + moon.rng.noise(wx * 0.01) * amp
      g.rect("fill", x, y - cam_y * par * 0.2, 4, h)
    end
  end
  g.set_color(0xf4f4f4c0)
  for i = 0, 6 do
    local cx = (i * 97 - cam_x * 0.1 + moon.sys.time() * 4) % (w + 80) - 40
    local cy = 18 + (i * 37) % 40
    g.ellipse("fill", cx, cy, 18, 6)
    g.ellipse("fill", cx + 10, cy - 3, 12, 6)
  end
  g.set_color("white")
end

-- replays check this every 60 ticks (`--record` / `--replay`)
function moon.hash()
  local w = moon.app.world()
  local p = w and w:find("player")
  if not p then return 0 end
  return moon.rng.hash(p._ctl.x, p._ctl.y, p._ctl.vx, p._ctl.vy, p.coins, p.deaths)
end

return {
  world = true,
  level = "level",
  level_opts = { solid = { 1 }, oneway = { 2 } },       -- IntGrid 3 = spikes (not solid)
  camera = { follow = "player", smooth = 8, lookahead = 0.25, deadzone_w = 24, deadzone_h = 30 },

  load = function(self)
    self.total_coins = self.world:count("coin")
  end,

  draw_back = function(self)
    -- the sky is screen-space: undo the camera for it
    local cx, cy = self.camera:position()
    local v = self.camera:visible(0)
    g.push()
    g.translate(v.x, v.y)
    draw_sky(cx, cy)
    g.pop()
  end,

  draw = function(self)
    -- spikes from the IntGrid
    local cells = self.world:_physics()
    local v = self.camera:visible(16)
    g.set_color(0xc0cbdcff)
    local x0, x1 = math.max(0, math.floor(v.x / 16)), math.floor((v.x + v.w) / 16)
    local y0, y1 = math.max(0, math.floor(v.y / 16)), math.floor((v.y + v.h) / 16)
    for y = y0, y1 do
      for x = x0, x1 do
        if cells:tile_at(x * 16 + 8, y * 16 + 8) == 3 then
          for k = 0, 3 do g.triangle("fill", x * 16 + k * 4, y * 16 + 16, x * 16 + k * 4 + 4, y * 16 + 16, x * 16 + k * 4 + 2, y * 16 + 9) end
        end
      end
    end
    g.set_color("white")
  end,

  hud = function(self)
    local p = self.world:find("player")
    if not p then return end
    g.set_color(0x1a1c2ca0)
    g.rect("fill", 4, 4, 92, 14, 3)
    g.set_color("white")
    g.print(("%d / %d   %.1fs"):format(p.coins, self.total_coins, p.time), 10, 6, { size = 10 })
    if p.deaths > 0 then g.print("x" .. p.deaths, g.width() - 30, 6, { size = 10, color = 0xb13e53ff }) end
  end,
}

