-- Green Hills — a small platformer showing: LDtk level + tiles, moon.platformer controller,
-- physics triggers, sprite animation, particles, procedural sounds, camera, scenes and transitions.
local art = require("art")

local g, input, audio = moon.gfx, moon.input, moon.audio

local Title, Game, Win = {}, {}, {}
local sfx = {}
local images = {}

function moon.load(args)
  input.bind("left", { "left", "a", "pad:dpleft", "axis:leftx-" })
  input.bind("right", { "right", "d", "pad:dpright", "axis:leftx+" })
  input.bind("down", { "down", "s", "pad:dpdown", "axis:lefty+" })
  input.bind("up", { "up", "w", "pad:dpup", "axis:lefty-" })
  input.bind("jump", { "space", "z", "k", "pad:a" })
  input.bind("confirm", { "enter", "space", "pad:a", "pad:start" })
  input.bind("cancel", { "escape", "pad:b" })

  sfx.jump = audio.synth({ wave = "square", freq = 330, slide = 900, sustain = 0.05, decay = 0.08, volume = 0.3, duty = 0.25 })
  sfx.coin = audio.synth({ wave = "square", freq = 988, arp = 1.5, arp_time = 0.05, sustain = 0.08, decay = 0.12, volume = 0.3 })
  sfx.stomp = audio.synth({ wave = "noise", freq = 400, slide = -600, sustain = 0.02, decay = 0.12, volume = 0.4 })
  sfx.hurt = audio.synth({ wave = "saw", freq = 220, slide = -300, sustain = 0.1, decay = 0.2, volume = 0.4 })
  sfx.win = audio.synth({ wave = "triangle", freq = 523, arp = 1.335, arp_time = 0.12, sustain = 0.25, decay = 0.3, volume = 0.5 })

  images.hero = art.sheet(art.hero_frames, art.palette)
  images.slime = art.sheet(art.slime_frames, art.palette)
  images.coin = art.sheet(art.coin_frames, art.palette)

  -- `moon2d examples/platformer -- play` skips the title (handy for screenshots and replays)
  moon.scene.switch(args[1] == "play" and Game or Title)
end

-- State hash for replay verification (checked every 60 ticks while recording/replaying).
function moon.hash()
  local G = Game
  if not G.player then return 0 end
  return moon.rng.hash(G.player.x, G.player.y, G.player.vx, G.player.vy, G.score, G.deaths)
end

-- ============================================================================ background
local function draw_background(cam_x, cam_y)
  local w, h = g.dimensions()
  g.gradient(0, 0, w, h, 0x29366fff, 0x73eff7ff)
  -- far hills (parallax 0.2), near hills (0.5)
  local layers = { { 0.2, 0x3b5dc9ff, 110, 26 }, { 0.5, 0x257179ff, 135, 18 } }
  for _, l in ipairs(layers) do
    local par, col, base, amp = l[1], l[2], l[3], l[4]
    g.set_color(col)
    local off = -(cam_x * par) % 64
    for x = -64, w + 64, 4 do
      local wx = x - off + cam_x * par
      local y = base + math.sin(wx * 0.03) * amp * 0.5 + moon.rng.noise(wx * 0.01) * amp
      g.rect("fill", x, y - cam_y * par * 0.2, 4, h)
    end
  end
  -- clouds
  g.set_color(0xf4f4f4c0)
  for i = 0, 6 do
    local cx = (i * 97 - cam_x * 0.1 + moon.sys.time() * 4) % (w + 80) - 40
    local cy = 18 + (i * 37) % 40
    g.ellipse("fill", cx, cy, 18, 6)
    g.ellipse("fill", cx + 10, cy - 3, 12, 6)
  end
  g.set_color("white")
end

-- ============================================================================ title
function Title.enter()
  Title.t = 0
end

function Title.update(dt)
  Title.t = Title.t + dt
  if input.pressed("confirm") then moon.scene.switch(Game, { transition = "circle", duration = 0.8 }) end
end

function Title.draw()
  draw_background(Title.t * 30, 0)
  local w, h = g.dimensions()
  g.print("GREEN HILLS", 0, 50, { size = 30, align = "center", width = w, color = 0x1a1c2cff })
  g.print("GREEN HILLS", 0, 48, { size = 30, align = "center", width = w, color = 0xffcd75ff })
  if math.floor(Title.t * 2) % 2 == 0 then
    g.print("press space / A", 0, 110, { size = 10, align = "center", width = w })
  end
  g.print("arrows/WASD move   space jump   down+jump drop", 0, h - 24, { size = 10, align = "center", width = w, color = 0x1a1c2cff })
  g.print("F1 stats   F3 shapes   ` console   F5 reload", 0, h - 13, { size = 10, align = "center", width = w, color = 0x1a1c2cff })
end

-- ============================================================================ game
local function hero_anim()
  local sheet = moon.anim.sheet(images.hero, 12, 14)
  return moon.anim.new(sheet, {
    idle = { frames = { 1 }, fps = 1 },
    run = { frames = { 2, 1, 3, 1 }, fps = 12, events = { [1] = "step", [3] = "step" } },
    jump = { frames = { 4 }, fps = 1 },
    fall = { frames = { 5 }, fps = 1 },
  }, "idle")
end

function Game.enter()
  local G = Game
  G.map = moon.tilemap.load("level.ldtk")
  G.world = moon.physics.world({ cell_size = 32 })
  local cells, cols, rows, size = G.map:grid("Collision")
  G.world:set_tiles(cols, rows, size, size, cells, { solid = { 1 }, oneway = { 2 } })
  G.map_w, G.map_h = G.map:size()
  G.coins, G.slimes, G.score, G.total, G.time, G.deaths = {}, {}, 0, 0, 0, 0
  G.dust = moon.fx.particles({ max = 200, life = { 0.2, 0.45 }, speed = { 10, 40 }, angle = -math.pi / 2, spread = math.pi, gravity = { 0, 80 }, size = { 3, 0 }, colors = { 0xf4f4f4ff, 0x94b0c200 } })
  G.sparkle = moon.fx.particles({ max = 300, life = { 0.3, 0.6 }, speed = { 30, 90 }, spread = math.pi * 2, gravity = { 0, 120 }, size = { 3, 1 }, colors = { 0xffcd75ff, 0xef7d57ff, 0xb13e5300 }, blend = "add" })

  for _, e in ipairs(G.map:entities()) do
    if e.name == "Player" then
      G.spawn_x, G.spawn_y = e.x + 2, e.y + 2
    elseif e.name == "Coin" then
      local c = { x = e.x + 4, y = e.y + 4, t = math.random() * 3 }
      c.body = G.world:add(c.x, c.y, 8, 8, { kind = "trigger", layer = 4, data = { kind = "coin", coin = c } })
      G.coins[#G.coins + 1] = c
      G.total = G.total + 1
    elseif e.name == "Slime" then
      local s = { x = e.x, y = e.y + 7, home = e.x, range = e.fields.range or 48, dir = 1, alive = true, t = 0 }
      s.body = G.world:add(s.x, s.y, 12, 9, { kind = "trigger", layer = 8, data = { kind = "slime", slime = s } })
      G.slimes[#G.slimes + 1] = s
    elseif e.name == "Goal" then
      G.goal = { x = e.x, y = e.y - 16, w = 16, h = 32 }
      G.world:add(G.goal.x, G.goal.y, G.goal.w, G.goal.h, { kind = "trigger", layer = 16, data = { kind = "goal" } })
    end
  end

  G.player = moon.platformer.new(G.world, G.spawn_x, G.spawn_y, 8, 13, { mask = 1 + 4 + 8 + 16, layer = 2 })
  G.anim = hero_anim()
  G.anim.on_event = function(name)
    if name == "step" and G.player.on_ground then G.dust:emit(1, G.player.x + 4, G.player.y + 13) end
  end
  G.squash = { x = 1, y = 1 }
  G.cam = moon.camera.new({ smooth = 8, lookahead = 0.25, deadzone_w = 24, deadzone_h = 30 })
  G.cam:set_bounds(0, 0, G.map_w, G.map_h)
  G.cam:look_at(G.spawn_x, G.spawn_y)
  moon.debug.world(G.world, G.cam)
  moon.debug.watch("player", function() return ("%.1f, %.1f  v=%.0f,%.0f %s"):format(G.player.x, G.player.y, G.player.vx, G.player.vy, G.player.state) end)
end

local function hurt()
  local G = Game
  sfx.hurt:play()
  G.cam:add_trauma(0.6)
  G.deaths = G.deaths + 1
  G.sparkle:emit(30, G.player.x + 4, G.player.y + 6)
  G.player:teleport(G.spawn_x, G.spawn_y)
end

function Game.update(dt)
  local G = Game
  if input.pressed("cancel") then
    moon.scene.switch(Title, { transition = "fade" })
    return
  end
  G.time = G.time + dt
  local p = G.player
  p:update(dt, {
    x = input.axis("left", "right"),
    jump = input.pressed("jump"),
    jump_held = input.down("jump"),
    down = input.down("down"),
  })
  if p.jumped then
    sfx.jump:play({ pitch = 0.95 + math.random() * 0.1 })
    G.squash.x, G.squash.y = 0.7, 1.3
    G.dust:emit(4, p.x + 4, p.y + 13)
  end
  if p.landed then
    G.squash.x, G.squash.y = 1.3, 0.75
    G.dust:emit(6, p.x + 4, p.y + 13)
  end
  G.squash.x = moon.util.damp(G.squash.x, 1, 14, dt)
  G.squash.y = moon.util.damp(G.squash.y, 1, 14, dt)

  -- triggers touched by the last move
  for _, h in ipairs(p.hits or {}) do
    local d = h.data
    if h.kind == "trigger" and d then
      if d.kind == "coin" and not d.coin.taken then
        d.coin.taken = true
        G.world:remove(d.coin.body)
        G.score = G.score + 1
        sfx.coin:play({ pitch = 1 + (G.score % 5) * 0.05 })
        G.sparkle:emit(16, d.coin.x + 4, d.coin.y + 4)
      elseif d.kind == "slime" and d.slime.alive then
        if p.vy > 0 and p.y + p.h - 6 < d.slime.y then
          d.slime.alive = false
          G.world:remove(d.slime.body)
          p.vy = -200
          sfx.stomp:play()
          G.cam:add_trauma(0.3)
          G.sparkle:emit(20, d.slime.x + 6, d.slime.y + 4)
        else
          hurt()
          return
        end
      elseif d.kind == "goal" then
        sfx.win:play()
        moon.scene.switch(Win, { transition = "fade", duration = 1 }, G.score, G.total, G.time, G.deaths)
        return
      end
    end
  end
  -- spikes (IntGrid value 3) and falling out of the map
  local v = G.world:tile_at(p.x + 4, p.y + p.h + 1)
  if (v == 3 and p.on_ground) or p.y > G.map_h + 32 then
    hurt()
  end

  -- slimes patrol
  for _, s in ipairs(G.slimes) do
    if s.alive then
      s.t = s.t + dt
      s.x = s.x + s.dir * 18 * dt
      if math.abs(s.x - s.home) > s.range then s.dir = -s.dir end
      G.world:set_rect(s.body, s.x, s.y)
    end
  end
  for _, c in ipairs(G.coins) do c.t = c.t + dt end

  -- animation
  local st = p.state
  G.anim:play(st == "wall" and "fall" or st)
  G.anim:update(dt)
  G.dust:update(dt)
  G.sparkle:update(dt)
  G.cam:follow(p.x + 4, p.y + 6, p.vx, 0)
  G.cam:update(dt)
end

function Game.draw(alpha)
  local G = Game
  local cx, cy = G.cam:position(alpha)
  draw_background(cx, cy)
  G.cam:attach(alpha)
  G.map:draw(nil, G.cam:visible(16))
  -- spikes from the IntGrid
  local cells, cols, rows, size = G.map:grid("Collision")
  g.set_color(0xc0cbdcff)
  local vis = G.cam:visible(16)
  local x0, x1 = math.max(0, math.floor(vis.x / size)), math.min(cols - 1, math.floor((vis.x + vis.w) / size))
  for y = 0, rows - 1 do
    for x = x0, x1 do
      if cells[y * cols + x + 1] == 3 then
        for k = 0, 3 do g.triangle("fill", x * size + k * 4, y * size + 16, x * size + k * 4 + 4, y * size + 16, x * size + k * 4 + 2, y * size + 9) end
      end
    end
  end
  g.set_color("white")
  -- goal flag
  if G.goal then
    g.set_color(0xc0cbdcff)
    g.rect("fill", G.goal.x + 7, G.goal.y, 2, G.goal.h)
    g.set_color(0xb13e53ff)
    local wave = math.sin(moon.sys.time() * 6) * 2
    g.polygon("fill", G.goal.x + 9, G.goal.y, G.goal.x + 22, G.goal.y + 4 + wave, G.goal.x + 9, G.goal.y + 9)
    g.set_color("white")
  end
  -- coins
  for _, c in ipairs(G.coins) do
    if not c.taken then
      local f = ({ 1, 2, 3, 2 })[math.floor(c.t * 8) % 4 + 1]
      g.draw_quad(images.coin, (f - 1) * 8, 0, 8, 8, c.x, c.y + math.sin(c.t * 3) * 1.5)
    end
  end
  -- slimes
  for _, s in ipairs(G.slimes) do
    if s.alive then
      local f = math.floor(s.t * 4) % 2
      g.draw_quad(images.slime, f * 12, 0, 12, 9, s.x + 6, s.y, 0, -s.dir, 1, 6, 0)
    end
  end
  -- player (interpolated, squash & stretch around the feet)
  local px, py = G.player:position(alpha)
  G.anim:draw(px + 4, py + 13, { ox = 6, oy = 14, sx = G.squash.x, sy = G.squash.y, flip_x = G.player.facing < 0 })
  G.dust:draw()
  G.sparkle:draw()
  G.cam:detach()

  -- HUD
  local w = g.width()
  g.set_color(0x1a1c2ca0)
  g.rect("fill", 4, 4, 92, 14, 3)
  g.set_color("white")
  g.draw_quad(images.coin, 0, 0, 8, 8, 8, 7)
  g.print(("%d / %d   %.1fs"):format(G.score, G.total, G.time), 20, 6, { size = 10 })
  if G.deaths > 0 then g.print("x" .. G.deaths, w - 30, 6, { size = 10, color = 0xb13e53ff }) end
end

-- ============================================================================ win
function Win.enter(_, score, total, time, deaths)
  Win.score, Win.total, Win.time, Win.deaths = score, total, time, deaths
  Win.fx = moon.fx.particles({ max = 400, rate = 60, life = { 1, 2 }, speed = { 40, 120 }, angle = -math.pi / 2, spread = 1.2, gravity = { 0, 90 }, size = { 3, 1 }, colors = { 0xffcd75ff, 0x38b764ff, 0x41a6f6ff, 0xb13e5300 } })
  Win.fx:move_to(g.width() / 2, g.height())
end

function Win.update(dt)
  Win.fx:update(dt)
  if input.pressed("confirm") then moon.scene.switch(Game, { transition = "circle", duration = 0.8 }) end
end

function Win.draw()
  local w, h = g.dimensions()
  g.clear(0x1a1c2cff)
  Win.fx:draw()
  g.print("YOU MADE IT!", 0, 40, { size = 20, align = "center", width = w, color = 0xffcd75ff })
  g.print(("coins %d / %d\ntime %.1f s\nfalls %d"):format(Win.score, Win.total, Win.time, Win.deaths), 0, 80, { size = 10, align = "center", width = w })
  g.print("press space to play again", 0, 140, { size = 10, align = "center", width = w, color = 0x94b0c2ff })
end
