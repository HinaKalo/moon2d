-- Star Lanes — a vertical shooter showing: sprite batches for hundreds of bullets, bullet patterns
-- scripted with coroutines (moon.timer.script), particles with additive blending, trauma-based
-- screen shake, post-processing (P cycles bloom / CRT / off) and procedural sounds.
local g, input, util = moon.gfx, moon.input, moon.util

local W, H
local S = {}          -- game state
local img = {}
local sfx = {}
local posts, post_i = {}, 1
local rng

-- ---------------------------------------------------------------------------- art
local function glow_image(r, color)
  local s = r * 2
  return g.new_image(s, s, function(x, y)
    local d = util.dist(x + 0.5, y + 0.5, r, r) / r
    if d > 1 then return 0 end
    local a = (1 - d) ^ 1.5
    local c = color
    local cr, cg, cb = (c >> 24) & 255, (c >> 16) & 255, (c >> 8) & 255
    local white = math.max(0, 1 - d * 2.5)
    return g.rgba((cr + (255 - cr) * white) / 255, (cg + (255 - cg) * white) / 255, (cb + (255 - cb) * white) / 255, a)
  end)
end

local function star_image()
  return g.new_image(1, 1, function() return 0xffffffff end)
end

-- ---------------------------------------------------------------------------- setup
function moon.load()
  W, H = g.dimensions()
  input.bind("left", { "left", "a", "pad:dpleft", "axis:leftx-" })
  input.bind("right", { "right", "d", "pad:dpright", "axis:leftx+" })
  input.bind("up", { "up", "w", "pad:dpup", "axis:lefty-" })
  input.bind("down", { "down", "s", "pad:dpdown", "axis:lefty+" })
  input.bind("fire", { "z", "space", "j", "pad:a", "pad:rt" })
  input.bind("focus", { "shift", "pad:x", "pad:lt" })
  input.bind("post", { "p", "pad:select" })
  input.bind("start", { "enter", "space", "pad:start", "pad:a" })

  img.pbullet = glow_image(4, 0x73eff7ff)
  img.ebullet = glow_image(4, 0xff6b97ff)
  img.big = glow_image(7, 0xffcd75ff)
  img.star = star_image()
  img.batch_p = g.batch(img.pbullet)
  img.batch_e = g.batch(img.ebullet)
  img.batch_big = g.batch(img.big)
  img.stars = g.batch(img.star)

  sfx.shot = moon.audio.synth({ wave = "square", freq = 1400, slide = -4000, sustain = 0.01, decay = 0.05, volume = 0.12, voices = 8 })
  sfx.boom = moon.audio.synth({ wave = "noise", freq = 220, slide = -200, sustain = 0.05, decay = 0.35, volume = 0.45, voices = 6 })
  sfx.hit = moon.audio.synth({ wave = "triangle", freq = 600, slide = -900, sustain = 0.01, decay = 0.06, volume = 0.2, voices = 6 })
  sfx.die = moon.audio.synth({ wave = "saw", freq = 300, slide = -500, sustain = 0.2, decay = 0.6, volume = 0.5 })

  posts = { { name = "bloom", list = { moon.post.bloom(0.75, 1.1) } }, { name = "crt", list = { moon.post.crt(0.06, 0.1), moon.post.vignette(0.25) } }, { name = "off", list = {} } }
  g.set_post(table.unpack(posts[post_i].list))

  S.stars = {}
  for i = 1, 120 do
    S.stars[i] = { x = math.random() * W, y = math.random() * H, v = 20 + math.random() * 120 }
  end
  S.fx = moon.fx.particles({ max = 2000, life = { 0.25, 0.7 }, speed = { 30, 160 }, spread = math.pi * 2, damping = 2, size = { 4, 0 }, colors = { 0xffffffff, 0xffcd75ff, 0xef7d57ff, 0xb13e5300 }, blend = "add" })
  S.sparks = moon.fx.particles({ max = 500, life = { 0.1, 0.25 }, speed = { 40, 120 }, angle = -math.pi / 2, spread = 1.2, size = { 2, 0 }, colors = { 0x73eff7ff, 0x41a6f600 }, blend = "add" })
  S.cam = moon.camera.new({ smooth = 0, max_shake = 6, pixel_snap = true })
  S.mode = "title"
  S.hi = 0
  local saved = moon.save.settings_read({ hi = 0 })
  S.hi = saved.hi
end

local function new_game()
  rng = moon.rng.new(moon.seed)
  S.mode = "play"
  S.player = { x = W / 2, y = H - 40, cool = 0, inv = 2, lives = 3 }
  S.pb, S.eb, S.enemies = {}, {}, {}
  S.score, S.wave = 0, 0
  S.timer = moon.timer.new()
  S.timer:script(function(wait)
    while true do
      S.wave = S.wave + 1
      if S.wave % 4 == 0 then
        S.spawn_boss()
        wait.until_(function() return S.boss == nil end)
        wait(1.5)
      else
        S.spawn_wave(S.wave)
        wait(5 - math.min(2.5, S.wave * 0.2))
      end
    end
  end)
end

-- ---------------------------------------------------------------------------- bullets
local function fire_enemy(x, y, angle, speed, big)
  local list = S.eb
  list[#list + 1] = { x = x, y = y, vx = math.cos(angle) * speed, vy = math.sin(angle) * speed, r = big and 5 or 3, big = big }
end

local function aim(x, y)
  local p = S.player
  return math.atan(p.y - y, p.x - x)
end

local function ring(x, y, n, speed, offset, big)
  for i = 0, n - 1 do fire_enemy(x, y, offset + i / n * math.pi * 2, speed, big) end
end

-- ---------------------------------------------------------------------------- enemies
function S.spawn_wave(n)
  local count = 4 + math.min(8, n)
  local kind = n % 3
  for i = 1, count do
    S.timer:after(i * 0.25, function()
      local e = { hp = 3 + n // 2, r = 8, t = 0, kind = kind, score = 100 }
      if kind == 0 then
        e.x, e.y = (i % 2 == 0) and -10 or W + 10, 40 + (i % 3) * 20
        e.vx = (i % 2 == 0) and 60 or -60
        e.vy = 10
      elseif kind == 1 then
        e.x, e.y, e.vx, e.vy = 30 + (i - 1) / (count - 1) * (W - 60), -12, 0, 45
        e.wobble = i
      else
        e.x, e.y, e.vx, e.vy = W / 2 + math.sin(i) * 80, -12, 0, 70
      end
      e.fire = 1 + rng:float(0, 1.5)
      S.enemies[#S.enemies + 1] = e
    end)
  end
end

function S.spawn_boss()
  local b = { x = W / 2, y = -40, hp = 160 + S.wave * 20, max = 160 + S.wave * 20, r = 22, t = 0, boss = true, score = 5000 }
  S.boss = b
  S.enemies[#S.enemies + 1] = b
  -- the boss's attack script: patterns in sequence, forever
  b.script = S.timer:script(function(wait)
    while b.y < 60 do
      b.y = b.y + 1
      wait.frames(1)
    end
    local phase = 0
    while b.hp > 0 do
      phase = phase + 1
      if phase % 3 == 1 then
        for k = 1, 40 do
          if b.hp <= 0 then return end
          fire_enemy(b.x, b.y, k * 0.37, 80)
          fire_enemy(b.x, b.y, k * 0.37 + math.pi, 80)
          wait(0.05)
        end
      elseif phase % 3 == 2 then
        for _ = 1, 5 do
          if b.hp <= 0 then return end
          ring(b.x, b.y, 18, 70, rng:float(0, 1), true)
          wait(0.5)
        end
      else
        for _ = 1, 12 do
          if b.hp <= 0 then return end
          local a = aim(b.x, b.y)
          for s = -2, 2 do fire_enemy(b.x, b.y + 10, a + s * 0.12, 140) end
          wait(0.18)
        end
      end
      wait(0.6)
    end
  end)
end

local function explode(x, y, n, big)
  S.fx:emit(n, x, y)
  sfx.boom:play({ pitch = big and 0.6 or (0.9 + rng:float(0, 0.3)), volume = big and 1 or 0.6 })
  S.cam:add_trauma(big and 0.8 or 0.25)
end

-- ---------------------------------------------------------------------------- update
local function update_stars(dt)
  for _, s in ipairs(S.stars) do
    s.y = s.y + s.v * dt
    if s.y > H then s.y, s.x = 0, math.random() * W end
  end
end

function moon.update(dt)
  update_stars(dt)
  S.fx:update(dt)
  S.sparks:update(dt)
  S.cam:update(dt)
  if input.pressed("post") then
    post_i = post_i % #posts + 1
    g.set_post(table.unpack(posts[post_i].list))
  end
  if S.mode ~= "play" then
    if input.pressed("start") then new_game() end
    return
  end
  S.timer:update(dt)
  local p = S.player
  -- player
  local dx, dy = input.vector("left", "right", "up", "down")
  local speed = input.down("focus") and 70 or 140
  p.x = util.clamp(p.x + dx * speed * dt, 8, W - 8)
  p.y = util.clamp(p.y + dy * speed * dt, 8, H - 8)
  p.cool = p.cool - dt
  p.inv = math.max(0, p.inv - dt)
  if input.down("fire") and p.cool <= 0 then
    p.cool = 0.08
    local spread = input.down("focus") and 0.04 or 0.15
    for i = -1, 1 do
      S.pb[#S.pb + 1] = { x = p.x + i * 5, y = p.y - 8, vx = math.sin(i * spread) * 360, vy = -math.cos(i * spread) * 360 }
    end
    sfx.shot:play({ volume = 0.5 })
  end
  -- player bullets
  util.remove_if(S.pb, function(b)
    b.x, b.y = b.x + b.vx * dt, b.y + b.vy * dt
    if b.y < -8 then return true end
    for _, e in ipairs(S.enemies) do
      if e.hp > 0 and util.dist2(b.x, b.y, e.x, e.y) < (e.r + 3) ^ 2 then
        e.hp = e.hp - 1
        e.flash = 0.06
        S.sparks:emit(3, b.x, b.y)
        sfx.hit:play({ volume = 0.4, pitch = 1 + rng:float(0, 0.3) })
        if e.hp <= 0 then
          S.score = S.score + e.score
          explode(e.x, e.y, e.boss and 300 or 40, e.boss)
          if e.boss then
            S.boss = nil
            -- cancel bullets into points
            for _, eb in ipairs(S.eb) do S.fx:emit(2, eb.x, eb.y) end
            S.score = S.score + #S.eb * 10
            S.eb = {}
          end
        end
        return true
      end
    end
    return false
  end)
  -- enemies
  util.remove_if(S.enemies, function(e)
    if e.hp <= 0 then return true end
    e.t = e.t + dt
    e.flash = math.max(0, (e.flash or 0) - dt)
    if not e.boss then
      e.x = e.x + e.vx * dt + (e.wobble and math.sin(e.t * 3 + e.wobble) * 40 * dt or 0)
      e.y = e.y + e.vy * dt
      e.fire = e.fire - dt
      if e.fire <= 0 and e.y > 0 and e.y < H * 0.7 then
        e.fire = 1.6 - math.min(1, S.wave * 0.08)
        if e.kind == 2 then ring(e.x, e.y, 8, 60, e.t) else fire_enemy(e.x, e.y, aim(e.x, e.y), 90) end
      end
      if e.y > H + 20 or e.x < -30 or e.x > W + 30 then return true end
    else
      e.x = W / 2 + math.sin(e.t * 0.7) * 70
    end
    if p.inv <= 0 and util.dist2(p.x, p.y, e.x, e.y) < (e.r + 3) ^ 2 then S.hurt() end
    return false
  end)
  -- enemy bullets (hitbox is tiny: 2px, the usual shmup rule)
  util.remove_if(S.eb, function(b)
    b.x, b.y = b.x + b.vx * dt, b.y + b.vy * dt
    if b.x < -10 or b.x > W + 10 or b.y < -10 or b.y > H + 10 then return true end
    if p.inv <= 0 and util.dist2(p.x, p.y, b.x, b.y) < (b.r - 1 + 2) ^ 2 then
      S.hurt()
      return true
    end
    return false
  end)
end

function S.hurt()
  local p = S.player
  p.lives = p.lives - 1
  p.inv = 2.5
  sfx.die:play()
  explode(p.x, p.y, 120, true)
  S.eb = {}
  if p.lives <= 0 then
    S.mode = "over"
    if S.score > S.hi then
      S.hi = S.score
      moon.save.settings_write({ hi = S.hi })
    end
  end
end

function moon.hash()
  if not S.player then return 0 end
  return moon.rng.hash(S.player.x, S.player.y, S.score, #S.eb, #S.enemies)
end

-- ---------------------------------------------------------------------------- draw
local function draw_ship(x, y)
  g.set_color(0x41a6f6ff)
  g.polygon("fill", x, y - 9, x + 7, y + 7, x, y + 3, x - 7, y + 7)
  g.set_color(0x73eff7ff)
  g.polygon("fill", x, y - 5, x + 2, y + 2, x - 2, y + 2)
  g.set_color(0xffcd75ff)
  local fl = 3 + math.random() * 3
  g.triangle("fill", x - 2, y + 5, x + 2, y + 5, x, y + 5 + fl)
end

local function draw_enemy(e)
  local flash = (e.flash or 0) > 0
  if e.boss then
    g.set_color(flash and 0xffffffff or 0xb13e53ff)
    g.polygon("fill", e.x - 24, e.y - 6, e.x - 10, e.y - 16, e.x + 10, e.y - 16, e.x + 24, e.y - 6, e.x + 14, e.y + 14, e.x - 14, e.y + 14)
    g.set_color(0xef7d57ff)
    g.circle("fill", e.x, e.y, 6 + math.sin(e.t * 8))
  else
    g.set_color(flash and 0xffffffff or ({ 0xef7d57ff, 0xa7f070ff, 0xff6b97ff })[e.kind + 1])
    g.polygon("fill", e.x - 8, e.y - 6, e.x + 8, e.y - 6, e.x + 5, e.y + 7, e.x - 5, e.y + 7)
    g.set_color(0x1a1c2cff)
    g.rect("fill", e.x - 3, e.y - 2, 6, 3)
  end
end

function moon.draw()
  g.clear(0x0b0b1aff)
  g.push()
  g.translate(S.cam.shake_x, S.cam.shake_y)
  -- stars
  local sb = img.stars
  sb:clear()
  for _, s in ipairs(S.stars) do
    sb:color(s.v > 100 and 0xffffffff or 0x5d6d9aff)
    sb:add(s.x, s.y, 0, 1, s.v / 60)
  end
  g.set_color("white")
  sb:draw()
  if S.mode ~= "title" and S.player then
    for _, e in ipairs(S.enemies) do draw_enemy(e) end
    local p = S.player
    if p.lives > 0 and (p.inv <= 0 or math.floor(p.inv * 20) % 2 == 0) then draw_ship(p.x, p.y) end
    g.set_color("white")
    -- bullets in three batches (one draw call each)
    local bp, be, bb = img.batch_p, img.batch_e, img.batch_big
    bp:clear(); be:clear(); bb:clear()
    for _, b in ipairs(S.pb) do bp:add(b.x - 4, b.y - 4) end
    for _, b in ipairs(S.eb) do
      if b.big then bb:add(b.x - 7, b.y - 7) else be:add(b.x - 4, b.y - 4) end
    end
    g.blend("add")
    bp:draw(); be:draw(); bb:draw()
    g.blend("alpha")
    if input.down("focus") and p.lives > 0 then
      g.set_color(0xffffffff)
      g.circle("fill", p.x, p.y, 2)
    end
  end
  S.fx:draw()
  S.sparks:draw()
  g.pop()

  -- HUD
  g.set_color("white")
  if S.mode == "title" then
    g.print("STAR LANES", 0, 100, { size = 20, align = "center", width = W, color = 0x73eff7ff })
    g.print("press start", 0, 150, { size = 10, align = "center", width = W })
    g.print("arrows move  Z fire  shift focus  P effects", 0, 280, { size = 10, align = "center", width = W, color = 0x94b0c2ff })
    g.print(("hi %d"):format(S.hi), 0, 296, { size = 10, align = "center", width = W, color = 0x94b0c2ff })
    return
  end
  g.print(("%07d"):format(S.score), 4, 4, { size = 10 })
  g.print(("wave %d"):format(S.wave), 0, 4, { size = 10, align = "right", width = W - 4 })
  for i = 1, S.player.lives do draw_ship(W - 12 * i, H - 12) end
  if S.boss then
    g.set_color(0x1a1c2cff)
    g.rect("fill", 20, 18, W - 40, 4)
    g.set_color(0xb13e53ff)
    g.rect("fill", 20, 18, (W - 40) * S.boss.hp / S.boss.max, 4)
  end
  g.print(posts[post_i].name, 4, H - 14, { size = 10, color = 0x5d6d9aff })
  if S.mode == "over" then
    g.print("GAME OVER", 0, 130, { size = 20, align = "center", width = W, color = 0xff6b97ff })
    g.print(("score %d   hi %d\npress start"):format(S.score, S.hi), 0, 165, { size = 10, align = "center", width = W })
  end
  g.set_color("white")
end
