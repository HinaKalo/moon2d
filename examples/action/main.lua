-- 竹庭剑影 — a side-scrolling action RPG slice built for hit feel.
--   moon.action  frame-data moves + move graph (one button, contextual moves)
--   moon.feel    hitstop, slow motion, flash, kick/zoom, afterimages, impact frames
-- Art and audio: moon asset library (https://assets.moonl.cloud), fetched by tools/fetch_assets.py.
local g, input, feel = moon.gfx, moon.input, moon.feel
local action = moon.action
local sprites = require("sprites")
local vfx = require("vfx")
local combat = require("combat")
local player_mod = require("player")
local enemies = require("enemies")
local hud = require("hud")

local W, H
local S = { mode = "title", enemies = {}, witch_t = 0, chroma = 0, lightning = 4, flash = 0, wave = 0, time = 0, post_on = true }
local sounds = {}
local bg = {}
local posts = {}

local WAVES = {
  { "第一阵", "许绫 · 双短刀", { "twin", "twin" } },
  { "第二阵", "罗锦 · 藤牌 — 重击、挑天、追风可破防", { "twin", "shield", "twin" } },
  { "第三阵", "韩岱 · 长柄刀 — 红光「危」只能闪避", { "glaive", "twin", "shield" } },
  { "第四阵", "乱战", { "twin", "shield", "glaive", "twin" } },
  { "首领", "梁震 · 长枪", { "boss" }, boss = true },
}

-- ============================================================================ services for modules
local game = { enemies = S.enemies, hud = hud, witch_t = 0 }

function game.sfx(name, opts)
  local s = sounds[name]
  if s then s:play(opts) end
end

function game.chroma(a) S.chroma = math.max(S.chroma, a) end

function game.token(e)
  if e.boss then return true end
  local n = 0
  for _, o in ipairs(S.enemies) do
    if o ~= e and o.alive and o.state == "free" and o:attacking() then n = n + 1 end
  end
  return n < 2
end

function game.on_enemy_dead(e, att, h)
  hud.style_bonus(e.boss and 300 or 40, e.boss and "首领击破" or nil)
  local left = 0
  for _, o in ipairs(S.enemies) do if o ~= e and o.alive and o.state ~= "dead" then left = left + 1 end end
  if left == 0 and S.spawn_queue == 0 then
    -- last enemy of the wave: dramatic finish
    feel.slowmo(0.15, e.boss and 1.2 or 0.7, 0.5)
    feel.zoom(0.1)
    feel.impact(e.boss and 4 or 2)
    game.chroma(2)
    game.sfx("bell", { volume = 0.8 })
    S.wave_clear_t = e.boss and 3.2 or 2.2
  end
end

function game.on_player_dead()
  S.mode_t = 0
  S.mode = "dead"
  moon.bgm.stop(2)
end

-- ============================================================================ setup
local function load_assets()
  local m = sprites.manifest
  for name, path in pairs(m.audio) do
    if not name:match("^bgm") then
      local voices = (name == "hit" or name == "swing_light") and 8 or 4
      sounds[name] = moon.audio.sound(path, { voices = voices })
    end
  end
  for name, path in pairs(m.backdrop) do bg[name] = g.image(path) end
  for _, a in ipairs({ "player", "twin", "shield", "glaive", "boss" }) do sprites.actor(a) end
end

function moon.load(args)
  W, H = g.dimensions()
  input.bind("left", { "a", "left", "pad:dpleft", "axis:leftx-" })
  input.bind("right", { "d", "right", "pad:dpright", "axis:leftx+" })
  input.bind("up", { "w", "up", "pad:dpup", "axis:lefty-" })
  input.bind("down", { "s", "down", "pad:dpdown", "axis:lefty+" })
  input.bind("attack", { "j", "mouse:left", "pad:x" })
  input.bind("heavy", { "k", "mouse:right", "pad:y" })
  input.bind("dodge", { "l", "shift", "pad:b", "pad:rb" })
  input.bind("jump", { "space", "pad:a" })
  input.bind("start", { "enter", "j", "space", "pad:start", "pad:a", "mouse:left" })
  input.bind("moves", { "tab", "pad:select" })
  input.bind("post", { "p" })
  load_assets()
  vfx.init()
  hud.setup(player_mod)
  combat.setup(game)
  enemies.setup(game)
  posts.vignette = moon.post.vignette(0.32)
  posts.chroma = moon.post.chromatic(0)
  g.set_post(posts.vignette, posts.chroma)
  S.cam = moon.camera.new({ smooth = 9, lookahead = 0.18, deadzone_w = 20, pixel_snap = true })
  S.cam:set_bounds(0, 0, combat.RIGHT + combat.LEFT, H)
  game.cam = S.cam
  S.player = player_mod.new(game, 300)
  game.player = S.player
  S.cam:look_at(S.player.x, H / 2)
  moon.bgm.play(sprites.manifest.audio.bgm_forest, { fade = 2, volume = 0.45 })
  moon.debug.watch("move", function() return (S.player.runner.name or "-") .. " f" .. S.player.runner.frame .. " chain " .. S.player.runner.chain end)
  moon.debug.watch("combo", function() return hud.combo .. " style " .. math.floor(hud.style) .. " " .. hud.RANKS[hud.rank].name end)
  -- F3: hurtboxes (green) and active hitboxes (red) of everyone, in world space
  moon.debug.world({ debug_draw = function()
    local actors = { S.player }
    for _, e in ipairs(S.enemies) do actors[#actors + 1] = e end
    for _, a in ipairs(actors) do
      if a.alive ~= false then
        g.set_color(0x38b764ff)
        g.rect("line", combat.hurtbox(a))
        g.set_color(0xe04040ff)
        for _, h in ipairs(a.runner:active_hits()) do g.rect("line", combat.hitbox(a, h)) end
      end
    end
    g.set_color("white")
  end }, S.cam)
  if args[1] == "play" then S.start() end
end

-- ============================================================================ flow
function S.start()
  S.mode = "play"
  S.time = 0
  feel.reset()
  vfx.reset()
  hud.reset()
  for i = #S.enemies, 1, -1 do S.enemies[i] = nil end
  S.player = player_mod.new(game, 300)
  game.player = S.player
  S.cam:look_at(S.player.x, H / 2)
  game.rng = moon.rng.new(moon.seed)
  S.wave = 0
  S.spawn_queue = 0
  S.next_wave()
  moon.bgm.play(sprites.manifest.audio.bgm_forest, { fade = 1, volume = 0.45 })
end

function S.next_wave()
  S.wave = S.wave + 1
  if S.wave > #WAVES then
    S.mode, S.mode_t = "victory", 0
    game.sfx("quest_clear", { volume = 1 })
    return
  end
  local w = WAVES[S.wave]
  hud.wave_banner(w[1], w[2])
  if w.boss then moon.bgm.play(sprites.manifest.audio.bgm_boss, { fade = 1.5, volume = 0.55 }) end
  S.spawn_queue = #w[3]
  local list = w[3]
  moon.timer.script(function(wait)
    wait(1.2)
    for i, kind in ipairs(list) do
      local side = (i % 2 == 0) and -1 or 1
      local x = S.player.x + side * (W / 2 + 30 + i * 8)
      x = math.max(combat.LEFT + 10, math.min(combat.RIGHT - 10, x))
      if math.abs(x - S.player.x) < 120 then x = S.player.x - side * 200 end
      local e = enemies.spawn(kind, x, side)
      S.enemies[#S.enemies + 1] = e
      if e.boss then S.boss = e end
      S.spawn_queue = S.spawn_queue - 1
      wait(0.45)
    end
  end)
end

-- ============================================================================ combat step
local overlap = action.overlap

local function resolve_hits()
  local p = S.player
  local pr = p.runner
  -- 弹刀: two active hitboxes meet
  if p.alive and pr.move and pr:phase() == "active" and not feel.frozen(p) then
    for _, e in ipairs(S.enemies) do
      local er = e.runner
      if e.alive and e.state == "free" and er.move and er:phase() == "active" and not er.move.unblockable and not feel.frozen(e) then
        local hit = false
        for _, ph in ipairs(pr:active_hits()) do
          local ax, ay, aw, ah = combat.hitbox(p, ph)
          for _, eh in ipairs(er:active_hits()) do
            local bx, by, bw, bh = combat.hitbox(e, eh)
            if overlap(ax, ay, aw, ah, bx, by, bw, bh) then hit = true end
          end
        end
        if hit then
          combat.clash(p, e)
          break
        end
      end
    end
  end
  -- player -> enemies (one move can cleave through several)
  if p.alive and pr.move then
    for _, h in ipairs(pr:active_hits()) do
      local hx, hy, hw, hh = combat.hitbox(p, h)
      for _, e in ipairs(S.enemies) do
        if e.alive and e.state ~= "dead" and e.state ~= "enter" then
          local ex, ey, ew, eh = combat.hurtbox(e)
          if overlap(hx, hy, hw, hh, ex, ey, ew, eh) and pr:register(h, e) then combat.resolve(p, h, e) end
        end
      end
    end
  end
  -- enemies -> player
  if p.alive then
    for _, e in ipairs(S.enemies) do
      local er = e.runner
      if e.alive and e.state == "free" and er.move and not feel.frozen(e) then
        for _, h in ipairs(er:active_hits()) do
          local hx, hy, hw, hh = combat.hitbox(e, h)
          local px, py, pw, ph = combat.hurtbox(p)
          if overlap(hx, hy, hw, hh, px, py, pw, ph) and er:register(h, p) then combat.resolve(e, h, p) end
        end
      end
    end
  end
end

-- ============================================================================ update
local function ambient(dt)
  -- rain and leaves live in screen space
  for _ = 1, 6 do vfx.rain:emit(1, math.random(-60, W + 20), -8) end
  if math.random() < 0.5 then vfx.splash:emit(2, math.random(0, W), combat.GROUND + math.random(2, 20)) end
  if math.random() < 0.04 then vfx.leaves:emit(1, math.random(0, W), -6) end
  S.lightning = S.lightning - dt
  if S.lightning <= 0 then
    S.lightning = 6 + math.random() * 9
    S.flash = 1
    moon.timer.after(0.12, function() S.flash = 0.7 end)
  end
  S.flash = math.max(0, S.flash - dt * 3)
end

function moon.update(dt)
  if input.pressed("moves") then hud.show_moves = not hud.show_moves end
  if input.pressed("post") then
    S.post_on = not S.post_on
    if S.post_on then g.set_post(posts.vignette, posts.chroma) else g.set_post() end
  end
  ambient(dt)
  vfx.update(dt)
  hud.update(dt)
  S.chroma = math.max(0, S.chroma - dt * 4)
  moon.post.chromatic(S.chroma * 2.2)
  -- the move list pauses the fight
  if hud.show_moves and S.mode == "play" then
    S.cam:update(dt)
    return
  end

  if S.mode == "title" then
    S.title_t = (S.title_t or 0) + dt
    S.player.anim_t = S.player.anim_t + dt
    if input.pressed("start") then
      input.consume("start")
      input.consume("attack")
      S.start()
    end
    S.cam:follow(S.player.x + math.sin(S.title_t * 0.2) * 200, H / 2)
    S.cam:update(dt)
    return
  end

  S.time = S.time + dt
  local p = S.player
  local gdt = feel.dt(dt)
  S.witch_t = math.max(0, S.witch_t - dt)
  game.witch_t = S.witch_t
  local pdt = S.witch_t > 0 and dt or gdt
  local edt = gdt * (S.witch_t > 0 and 0.35 or 1)

  if S.mode == "play" then p:read_input(input) end
  if p.alive then p:update(pdt) end
  for _, e in ipairs(S.enemies) do if e.alive then e:update(edt) end end
  -- remove finished enemies
  for i = #S.enemies, 1, -1 do if not S.enemies[i].alive then table.remove(S.enemies, i) end end
  if S.boss and not S.boss.alive then S.boss = nil end
  -- push apart (dashes and counters pass through)
  local bodies = { p }
  for _, e in ipairs(S.enemies) do if e.state ~= "dead" then bodies[#bodies + 1] = e end end
  p.ghosting = p.ghosting or (p.runner.move and p.runner.move.passthrough)
  combat.separate(bodies)
  if S.mode == "play" then resolve_hits() end

  -- wave flow
  if S.wave_clear_t then
    S.wave_clear_t = S.wave_clear_t - dt
    if S.wave_clear_t <= 0 then
      S.wave_clear_t = nil
      S.next_wave()
    end
  end

  S.cam:follow(p.x, H / 2, p.vx * 0.5, 0)
  S.cam.zoom = feel.zoom_factor()
  S.cam:update(dt)

  if S.mode == "dead" or S.mode == "victory" then
    S.mode_t = S.mode_t + dt
    if S.mode_t > 1.5 and input.pressed("start") then
      input.consume("start")
      S.start()
    end
  end
end

-- ============================================================================ drawing
local function draw_layer(img, parallax, y, cam_x, tint)
  local iw = img:width()
  local off = -((cam_x - W / 2) * parallax) % iw
  g.set_color(tint or "white")
  for x = off - iw, W, iw do g.draw(img, math.floor(x), y) end
end

local function draw_backdrop(cam_x)
  local flash = S.flash
  g.gradient(0, 0, W, H, g.rgba(0.07 + flash * 0.5, 0.09 + flash * 0.5, 0.16 + flash * 0.5, 1), g.rgba(0.18, 0.24, 0.3, 1))
  draw_layer(bg.sky, 0.05, -10, cam_x, g.rgba(0.55 + flash * 0.4, 0.62 + flash * 0.4, 0.75 + flash * 0.3, 1))
  draw_layer(bg.far, 0.18, 22, cam_x, g.rgba(0.32 + flash * 0.3, 0.4 + flash * 0.3, 0.48 + flash * 0.3, 1))
  -- mist band
  g.set_color(g.rgba(0.6, 0.7, 0.8, 0.12))
  g.rect("fill", 0, 120, W, 40)
  draw_layer(bg.mid, 0.4, 36, cam_x, g.rgba(0.55, 0.62, 0.68, 1))
  draw_layer(bg.front, 0.7, 42, cam_x, g.rgba(0.75, 0.8, 0.85, 1))
end

local function draw_ground()
  local cx = S.cam:position()
  local x0 = math.floor((cx - W) / 32) * 32
  g.set_color(0x2a2f3cff)
  g.rect("fill", x0, combat.GROUND, W * 2 + 64, H - combat.GROUND + 40)
  for x = x0, x0 + W * 2 + 64, 32 do
    local shade = ((x // 32) % 3 == 0) and 0x343a48ff or 0x30364400
    g.set_color(shade)
    g.rect("fill", x + 1, combat.GROUND + 1, 30, 9)
    g.set_color(0x262a36ff)
    g.rect("fill", x + 17, combat.GROUND + 12, 30, 10)
  end
  -- wet sheen
  g.set_color(0x9fb4d830)
  g.rect("fill", x0, combat.GROUND, W * 2 + 64, 1)
end

local function draw_shadow(a)
  local h = math.max(0, combat.GROUND - a.y)
  local k = math.max(0.3, 1 - h / 120)
  g.set_color(g.rgba(0, 0, 0, 0.35 * k))
  g.ellipse("fill", a.x, combat.GROUND + 1, 11 * k * a.scale, 3 * k)
  g.set_color("white")
end

local function draw_foreground(cam_x)
  -- dark bamboo stalks in front (parallax 1.35)
  g.set_color(0x0b1016e8)
  for i = 0, 7 do
    local wx = i * 230 + 60
    local x = (wx - (cam_x - W / 2) * 1.35) % (W + 260) - 130
    g.rect("fill", x, -10, 5, H + 20)
    for k = 0, 5 do g.rect("fill", x - 1, k * 44 + (i * 13) % 40, 7, 2) end
    g.polygon("fill", x + 5, 30 + i * 7, x + 26, 22 + i * 7, x + 5, 35 + i * 7)
  end
  g.set_color("white")
end

local function draw_actors(silhouette)
  local p = S.player
  local list = {}
  for _, e in ipairs(S.enemies) do list[#list + 1] = e end
  table.sort(list, function(a, b) return (a.boss and 1 or 0) < (b.boss and 1 or 0) end)
  for _, e in ipairs(list) do
    if silhouette then
      local anim, f = e:current_frame()
      feel.draw_flashed(e, function() sprites.draw(anim, f, e.x, e.y, e.facing, e.scale, e.spin or 0) end, 1, 0x000000ff)
    else
      e:draw()
    end
  end
  if p.alive then
    if silhouette then
      local anim, f = p:current_frame()
      feel.draw_flashed(p, function() sprites.draw(anim, f, p.x, p.y, p.facing) end, 1, 0x000000ff)
    else
      p:draw()
    end
  end
end

function moon.draw(alpha)
  local cam_x = S.cam:position(alpha)
  -- impact frames: black silhouettes on white
  if feel.impact_active() then
    g.clear(0xf4f4f4ff)
    local kx, ky = feel.offset()
    g.push()
    g.translate(kx, ky)
    S.cam:attach(alpha)
    draw_actors(true)
    S.cam:detach()
    g.pop()
    return
  end

  draw_backdrop(cam_x)
  local kx, ky = feel.offset()
  g.push()
  g.translate(math.floor(kx), math.floor(ky))
  S.cam:attach(alpha)
  draw_ground()
  vfx.draw_stains()
  vfx.draw_back()
  for _, e in ipairs(S.enemies) do draw_shadow(e) end
  if S.player.alive then draw_shadow(S.player) end
  feel.draw_ghosts()
  draw_actors(false)
  vfx.draw_front()
  if S.mode ~= "title" then hud.draw_world_bars(S.enemies) end
  -- hi-res text is composited above the canvas, so nothing may print under the move list
  if not hud.show_moves then feel.draw_popups() end
  S.cam:detach()
  g.pop()
  draw_foreground(cam_x)
  vfx.rain:draw()
  vfx.splash:draw()
  vfx.leaves:draw()
  -- witch time tint
  if S.witch_t > 0 then
    g.set_color(g.rgba(0.35, 0.15, 0.55, math.min(0.25, S.witch_t * 0.4)))
    g.rect("fill", 0, 0, W, H)
  end
  g.set_color("white")

  if S.mode == "title" then
    local t = S.title_t or 0
    g.set_color(0x0b0d18a0)
    g.rect("fill", 0, 56, W, 70)
    hud.outlined("竹庭剑影", 0, 62, 32, 0xf4f4f4ff, "center", W)
    hud.outlined("BAMBOO COURT · a moon2d action slice", 0, 98, 10, 0x94b0c2ff, "center", W)
    if math.floor(t * 2) % 2 == 0 then hud.outlined("按 J / 左键 / 手柄 A 开始", 0, 112, 10, 0xffe9a0ff, "center", W) end
    hud.outlined("J 攻击  K 重击  L 闪避  空格 跳 · 乱按也能打出连招 · Tab 招式表", 0, H - 16, 10, 0x94b0c2ff, "center", W)
    return
  end
  hud.draw(S.player, S.boss)
  if S.mode == "dead" then
    g.set_color(g.rgba(0.1, 0, 0, math.min(0.6, S.mode_t)))
    g.rect("fill", 0, 0, W, H)
    hud.outlined("败", 0, H / 2 - 40, 40, 0xff3040ff, "center", W)
    if S.mode_t > 1.5 then hud.outlined("按 J 再战", 0, H / 2 + 10, 10, 0xf4f4f4ff, "center", W) end
  elseif S.mode == "victory" then
    g.set_color(g.rgba(0, 0, 0, math.min(0.55, S.mode_t)))
    g.rect("fill", 0, 0, W, H)
    hud.outlined("胜 · 竹庭肃清", 0, 40, 26, 0xffe9a0ff, "center", W)
    local n = 0
    for _, a in ipairs(player_mod.AUTO) do if S.player.triggered[a.id] then n = n + 1 end end
    hud.outlined(("用时 %.1f 秒   最高连击 %d   六式 %d/6"):format(S.time, hud.best_combo, n), 0, 84, 10, 0xf4f4f4ff, "center", W)
    if S.mode_t > 1.5 then hud.outlined("按 J 再来一局", 0, 120, 10, 0x94b0c2ff, "center", W) end
  end
end

function moon.hash()
  local p = S.player
  return moon.rng.hash(math.floor(p.x), math.floor(p.y), p.hp, #S.enemies, hud.combo, S.wave)
end

function moon.quit()
  local n = {}
  for _, a in ipairs(player_mod.AUTO) do if S.player.triggered[a.id] then n[#n + 1] = a.name .. "x" .. S.player.triggered[a.id] end end
  print(("action: wave %d, best combo %d, max rank %s, auto moves %s"):format(S.wave, hud.best_combo, hud.RANKS[hud.max_rank or 1].name, table.concat(n, " ")))
  print(("  player hp %.0f/%.0f"):format(S.player.hp, S.player.max_hp))
end
