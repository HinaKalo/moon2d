-- Lantern Village — a top-down RPG slice showing: a map from strings with collision, NPC dialogue
-- driven by moon.story conditions, a quest, localization (English/中文), a day/night cycle with
-- moon.fx.lights and wall shadows, save/load through moon.save providers, and a moon.ui pause menu.
local g, input, util = moon.gfx, moon.input, moon.util
local L = moon.locale

local T = 16
local MAP = {
  "##############################",
  "#............~~~~...........T#",
  "#..####......~~~~....####....#",
  "#..#..#..L...~~~~..L.#..#....#",
  "#..#..#..............#..#....#",
  "#..##D#....M.........##D#....#",
  "#..........................T.#",
  "#.T....L..........E......L...#",
  "#............................#",
  "#....####...........###......#",
  "#....#..#....W......#.#..T...#",
  "#....##D#...........#D#......#",
  "#..T.......L.....L...........#",
  "#............................#",
  "##############################",
}
-- # wall  ~ water  T tree  L lantern  D door  M Mira  E elder  W well (the cat hides near it)

local S = {}

-- ---------------------------------------------------------------------------- dialogue graph
-- Text comes from the locale files (text_key); conditions read the story blackboard.
local GRAPH = {
  mira = { branch = {
    { cond = "quest == 'done'", next = "mira_after" },
    { cond = "quest == 'return'", next = "mira_reward" },
    { cond = "quest == 'cat'", next = "mira_waiting" },
    { next = "mira_hello" },
  } },
  mira_hello = { speaker = "Mira", text_key = "mira.hello", choices = {
    { text_key = "mira.accept", next = "mira_thanks", actions = { { "set", "quest", "cat" } } },
    { text_key = "mira.decline" },
  } },
  mira_thanks = { speaker = "Mira", text_key = "mira.thanks" },
  mira_waiting = { speaker = "Mira", text_key = "mira.waiting" },
  mira_reward = { speaker = "Mira", text_key = "mira.reward", next = nil, actions = { { "set", "quest", "done" }, { "tag", "has_lantern" }, { "call", "cat_home" } } },
  mira_after = { speaker = "Mira", text_key = "mira.after" },
  cat = { branch = { { cond = "quest == 'cat'", next = "cat_found" }, { next = "cat_idle" } } },
  cat_found = { speaker = "Cat", text_key = "cat.found", actions = { { "set", "quest", "return" }, { "call", "cat_follow" } } },
  cat_idle = { speaker = "Cat", text_key = "cat.idle" },
  elder = { branch = { { cond = "quest == 'done'", next = "elder_hero" }, { cond = "night", next = "elder_night" }, { next = "elder_hello" } } },
  elder_hello = { speaker = "Elder", text_key = "elder.hello" },
  elder_night = { speaker = "Elder", text_key = "elder.night" },
  elder_hero = { speaker = "Elder", text_key = "elder.hero" },
}

-- ---------------------------------------------------------------------------- setup
local function build_world()
  local grid = moon.grid.from_strings(MAP)
  S.cols, S.rows = grid.w, grid.h
  S.world = moon.physics.world({ cell_size = 32 })
  S.lights = moon.fx.lights({ ambient = 0x101830ff })
  S.lanterns, S.trees, S.npcs, S.doors = {}, {}, {}, {}
  local cells = {}
  for x, y, ch in grid:each() do
    local solid = ch == "#" or ch == "~" or ch == "T" or ch == "W"
    cells[y * S.cols + x + 1] = solid and 1 or 0
    local cx, cy = x * T + T / 2, y * T + T / 2
    if ch == "L" then
      S.lanterns[#S.lanterns + 1] = { x = cx, y = cy, light = S.lights:add({ x = cx, y = cy - 6, radius = 70, color = 0xffcd75ff, intensity = 1 }) }
      S.world:add(cx - 2, cy - 2, 4, 4)
    elseif ch == "T" then
      S.trees[#S.trees + 1] = { x = cx, y = cy }
    elseif ch == "M" then
      S.npcs.mira = { x = cx, y = cy, name = "Mira", color = 0xb13e53ff, node = "mira" }
    elseif ch == "E" then
      S.npcs.elder = { x = cx, y = cy, name = "Elder", color = 0x5d275dff, node = "elder" }
    elseif ch == "W" then
      S.well = { x = cx, y = cy }
      S.npcs.cat = { x = cx + 20, y = cy + 4, name = "Cat", color = 0xf4f4f4ff, node = "cat", small = true }
    elseif ch == "D" then
      S.doors[#S.doors + 1] = { x = x * T, y = y * T }
    end
  end
  S.world:set_tiles(S.cols, S.rows, T, T, cells)
  S.grid = grid
  for _, n in pairs(S.npcs) do
    n.body = S.world:add(n.x - 5, n.y - 5, 10, 10, { kind = "solid", data = n })
  end
end

local function set_language(lang)
  L.set(lang)
  moon.save.settings_write({ lang = lang, volume = S.volume })
end

function moon.load()
  input.bind("left", { "left", "a", "pad:dpleft", "axis:leftx-" })
  input.bind("right", { "right", "d", "pad:dpright", "axis:leftx+" })
  input.bind("up", { "up", "w", "pad:dpup", "axis:lefty-" })
  input.bind("down", { "down", "s", "pad:dpdown", "axis:lefty+" })
  input.bind("confirm", { "z", "e", "enter", "space", "pad:a" })
  input.bind("menu", { "escape", "pad:start" })
  L.load("en", "locales/en.json")
  L.load("zh", "locales/zh.json")
  local settings = moon.save.settings_read({ lang = "en", volume = 0.8 })
  S.volume = settings.volume
  moon.audio.set_volume("master", S.volume)
  L.set(settings.lang)

  build_world()
  S.player = { x = 6 * T, y = 8 * T, w = 10, h = 10, facing = 1, step = 0 }
  S.player.body = S.world:add(S.player.x, S.player.y, S.player.w, S.player.h, { kind = "actor" })
  S.story = moon.story.new()
  S.story:set("quest", "none")
  S.story:set("night", false)
  S.time_of_day = 0.55          -- 0..1, 0.75 = midnight
  S.cam = moon.camera.new({ smooth = 6 })
  S.cam:set_bounds(0, 0, S.cols * T, S.rows * T)
  S.cam:look_at(S.player.x, S.player.y)
  S.runner = moon.dialogue.new(GRAPH, {
    story = S.story, vars = { name = "Ash" },
    hooks = {
      cat_follow = function() S.npcs.cat.following = true end,
      cat_home = function()
        local c, m = S.npcs.cat, S.npcs.mira
        c.following = false
        c.x, c.y = m.x + 14, m.y + 2
        S.world:set_rect(c.body, c.x - 5, c.y - 5)
      end,
    },
  })
  S.box = moon.dialogue.box(S.runner, { h = 56, cps = 45 })
  S.blip = moon.audio.synth({ wave = "square", freq = 600, sustain = 0.005, decay = 0.02, volume = 0.08, voices = 4 })
  S.box.blip = S.blip
  S.toast, S.toast_t = nil, 0

  -- save providers: each system contributes its own part of the save file
  moon.save.version = 1
  moon.save.provider("player", function() return { x = S.player.x, y = S.player.y } end, function(d)
    S.player.x, S.player.y = d.x, d.y
    S.world:set_rect(S.player.body, d.x, d.y)
    S.cam:look_at(d.x, d.y)
  end)
  moon.save.provider("story", function() return S.story:serialize() end, function(d) S.story:deserialize(d) end)
  moon.save.provider("world", function()
    local c = S.npcs.cat
    return { time = S.time_of_day, cat = { x = c.x, y = c.y, following = c.following or false } }
  end, function(d)
    S.time_of_day = d.time
    local c = S.npcs.cat
    c.x, c.y, c.following = d.cat.x, d.cat.y, d.cat.following
    S.world:set_rect(c.body, c.x - 5, c.y - 5)
  end)
  moon.debug.world(S.world, S.cam)
end

local function toast(key)
  S.toast, S.toast_t = L.t(key), 2.5
end

local function nearest_npc()
  local p = S.player
  local best, bd = nil, 22
  for _, n in pairs(S.npcs) do
    local d = util.dist(p.x + 5, p.y + 5, n.x, n.y)
    if d < bd then best, bd = n, d end
  end
  return best
end

-- ---------------------------------------------------------------------------- update
function moon.update(dt)
  if S.toast_t > 0 then S.toast_t = S.toast_t - dt end
  if S.paused then return end
  if input.pressed("menu") and S.runner.done then
    input.consume("menu")   -- so the menu does not read this same Esc as "back" and close at once
    S.paused = true
    moon.ui.focus(nil)
    return
  end
  -- time of day: one full day per 120 s
  S.time_of_day = (S.time_of_day + dt / 120) % 1
  local night = S.time_of_day > 0.6 or S.time_of_day < 0.15
  if night ~= S.story:get("night") then S.story:set("night", night) end

  if not S.runner.done then
    S.box:update(dt)
  else
    local p = S.player
    local dx, dy = input.vector("left", "right", "up", "down")
    if dx ~= 0 then p.facing = dx > 0 and 1 or -1 end
    if dx ~= 0 or dy ~= 0 then p.step = p.step + dt * 10 end
    p.x, p.y = S.world:move(p.body, dx * 70 * dt, dy * 70 * dt)
    if input.pressed("confirm") then
      local n = nearest_npc()
      if n then
        input.consume("confirm")
        S.runner:start(n.node)
      end
    end
  end
  -- the cat follows the player once found
  local c = S.npcs.cat
  if c.following then
    local tx, ty = S.player.x - 8, S.player.y + 8
    c.x = util.damp(c.x, tx, 4, dt)
    c.y = util.damp(c.y, ty, 4, dt)
    S.world:set_rect(c.body, c.x - 5, c.y - 5)
  end
  S.cam:follow(S.player.x + 5, S.player.y + 5)
  S.cam:update(dt)
  -- lights: lanterns flicker; walls cast shadows
  local t = moon.sys.time()
  for i, l in ipairs(S.lanterns) do
    S.lights:set(l.light, { intensity = 0.9 + moon.rng.noise(t * 3, i) * 0.25 })
  end
  if S.story:has("has_lantern") then
    if not S.player_light then S.player_light = S.lights:add({ radius = 60, color = 0xffe0a0ff, intensity = 0.9 }) end
    S.lights:set(S.player_light, { x = S.player.x + 5, y = S.player.y + 5 })
  end
end

-- ---------------------------------------------------------------------------- draw
local function daylight()
  -- ambient color from the time of day
  local tod = S.time_of_day
  local k = (math.cos((tod - 0.25) * math.pi * 2) + 1) / 2   -- 1 at noon, 0 at midnight
  local r = util.lerp(0.08, 1, k)
  local gg = util.lerp(0.10, 1, k)
  local b = util.lerp(0.22, 1, k)
  return g.rgba(r, gg, b, 1), k
end

local function draw_map(vis)
  local x0, x1 = math.max(0, math.floor(vis.x / T)), math.min(S.cols - 1, math.floor((vis.x + vis.w) / T))
  local y0, y1 = math.max(0, math.floor(vis.y / T)), math.min(S.rows - 1, math.floor((vis.y + vis.h) / T))
  for y = y0, y1 do
    for x = x0, x1 do
      local ch = S.grid:get(x, y)
      local px, py = x * T, y * T
      if ch == "#" then
        g.set_color(0x566c86ff)
        g.rect("fill", px, py, T, T)
        g.set_color(0x333c57ff)
        g.rect("fill", px, py + T - 5, T, 5)
      elseif ch == "~" then
        g.set_color(0x3b5dc9ff)
        g.rect("fill", px, py, T, T)
        g.set_color(0x41a6f6ff)
        local w = math.sin(moon.sys.time() * 2 + x + y) * 3
        g.line(px + 3 + w, py + 6, px + 9 + w, py + 6)
      else
        g.set_color(((x * 7 + y * 13) % 5 == 0) and 0x2f8a5cff or 0x38b764ff)
        g.rect("fill", px, py, T, T)
        if ch == "D" then
          g.set_color(0x854c30ff)
          g.rect("fill", px + 3, py, T - 6, T)
        end
      end
    end
  end
  for _, tr in ipairs(S.trees) do
    g.set_color(0x5d3a2aff)
    g.rect("fill", tr.x - 2, tr.y, 4, 7)
    g.set_color(0x257179ff)
    g.circle("fill", tr.x, tr.y - 3, 8)
    g.set_color(0x2f8a5cff)
    g.circle("fill", tr.x - 2, tr.y - 5, 4)
  end
  if S.well then
    g.set_color(0x94b0c2ff)
    g.circle("fill", S.well.x, S.well.y, 7)
    g.set_color(0x1a1c2cff)
    g.circle("fill", S.well.x, S.well.y, 4)
  end
  for _, l in ipairs(S.lanterns) do
    g.set_color(0x333c57ff)
    g.rect("fill", l.x - 1, l.y - 4, 2, 10)
    g.set_color(0xffcd75ff)
    g.rect("fill", l.x - 3, l.y - 9, 6, 6, 1)
  end
end

local function draw_person(x, y, color, facing, step, small)
  local bob = math.floor(math.sin(step or 0) * 1.2)
  if small then
    g.set_color(color)
    g.ellipse("fill", x, y + 2, 5, 3)
    g.circle("fill", x + 4 * (facing or 1), y - 1, 3)
    g.set_color(0x1a1c2cff)
    g.point(x + 5 * (facing or 1), y - 2)
    return
  end
  g.set_color(0x1a1c2c80)
  g.ellipse("fill", x, y + 7, 5, 2)
  g.set_color(color)
  g.rect("fill", x - 4, y - 2 + bob, 8, 8, 2)
  g.set_color(0xffcd75ff)
  g.circle("fill", x, y - 5 + bob, 4)
  g.set_color(0x1a1c2cff)
  g.point(x + (facing or 1) * 2, y - 6 + bob)
end

function moon.draw(alpha)
  g.clear(0x1a1c2cff)
  S.cam:attach(alpha)
  local vis = S.cam:visible(T)
  draw_map(vis)
  for _, n in pairs(S.npcs) do draw_person(n.x, n.y, n.color, 1, 0, n.small) end
  local p = S.player
  draw_person(p.x + 5, p.y + 5, 0x41a6f6ff, p.facing, p.step)
  S.cam:detach()

  -- lighting: walls in view occlude, ambient follows the time of day
  local amb, k = daylight()
  if k < 0.98 then
    S.lights:set_ambient(amb)
    S.lights:clear_occluders()
    local x0, x1 = math.max(0, math.floor(vis.x / T)), math.min(S.cols - 1, math.floor((vis.x + vis.w) / T))
    local y0, y1 = math.max(0, math.floor(vis.y / T)), math.min(S.rows - 1, math.floor((vis.y + vis.h) / T))
    for y = y0, y1 do
      for x = x0, x1 do
        if S.grid:get(x, y) == "#" then S.lights:occluder(x * T, y * T, T, T) end
      end
    end
    for i, l in ipairs(S.lanterns) do S.lights:set(l.light, { on = k < 0.75 }) end
    S.lights:draw(S.cam:view(alpha))
  end

  -- HUD
  local W, H = g.dimensions()
  local q = S.story:get("quest")
  g.set_color(0x1a1c2cb0)
  g.rect("fill", 0, 0, W, 15)
  g.print(L.t("quest." .. q), 4, 1, { color = q == "done" and 0xa7f070ff or 0xf4f4f4ff })
  local n = nearest_npc()
  if n and S.runner.done then
    local sx, sy = S.cam:to_screen(n.x, n.y - 14)
    g.set_color(0xffcd75ff)
    g.print("!", sx - 2, sy - 4 + math.sin(moon.sys.time() * 6) * 1.5)
  end
  S.box:draw()
  if S.toast_t > 0 then
    g.print(S.toast, 0, H - 30, { align = "center", width = W, color = 0xffcd75ff })
  end
  if S.runner.done and not S.paused then
    g.print(L.t("ui.hint"), 0, H - 14, { align = "center", width = W, color = 0xf4f4f4a0 })
  end
  if S.paused then S.menu() end
  g.set_color("white")
end

-- ---------------------------------------------------------------------------- pause menu (moon.ui)
local langs = { "en", "zh" }
local lang_names = { "English", "中文" }

function S.menu()
  local ui = moon.ui
  local W, H = g.dimensions()
  g.set_color(0x00000080)
  g.rect("fill", 0, 0, W, H)
  ui.begin()
  ui.panel(W / 2 - 70, 24, 140, nil, { title = L.t("ui.paused") })
  if ui.button(L.t("ui.resume")) or ui.back() then S.paused = false end
  if ui.button(L.t("ui.save")) then
    if moon.save.write("slot1", { quest = S.story:get("quest") }) then toast("ui.saved") end
    S.paused = false
  end
  if ui.button(L.t("ui.load")) then
    if moon.save.exists("slot1") then
      moon.save.read("slot1")
      toast("ui.loaded")
    else
      toast("ui.no_save")
    end
    S.paused = false
  end
  local idx = 1
  for i, l in ipairs(langs) do if l == L.current then idx = i end end
  local nidx = ui.select(L.t("ui.language"), lang_names, idx)
  if nidx ~= idx then set_language(langs[nidx]) end
  local v = ui.slider(L.t("ui.volume"), S.volume, 0, 1, { step = 0.1 })
  if v ~= S.volume then
    S.volume = v
    moon.audio.set_volume("master", v)
    moon.save.settings_write({ lang = L.current, volume = v })
  end
  if ui.button(L.t("ui.quit")) then moon.sys.quit() end
  ui.end_panel()
  ui.finish()
end

function moon.hash()
  return moon.rng.hash(S.player.x, S.player.y, S.story:get("quest"), S.time_of_day)
end
