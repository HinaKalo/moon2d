-- moon.app — a game made of folders; main.lua is optional.
--
--   conf.lua        return { title = "Slime Hunt", width = 320, height = 180, start = "play",
--                            controls = { jump = { "space", "z", "pad:a" } }, lang = "zh" }
--   scenes/*.lua    scene definitions (below); the file name is the scene name
--   entities/*.lua  prefabs (moon.world.prefab), file name = prefab name
--   systems/*.lua   systems (moon.world.system), file name = system name
--   components.lua  return { health = { hp = 10, max = 10 }, ... }  (defaults per component)
--   data/*.lua|json content tables: moon.app.data.items (moon.data, validated when schemas exist)
--   locale/<lang>.lua|json   translations (moon.locale)
--   ui/theme.lua    overrides for moon.ui.theme; ui/<screen>.lua replaces a built-in screen
--   assets/         moon.assets
--
-- Flow: title screen -> conf.start (default "play"); Esc/Start pauses scenes that have a world;
-- settings, rebinding, save slots, game over and credits are built in (moon.screens).
-- A command-line argument naming a scene skips the title (`moon2d mygame -- play`).
--
-- A scene definition is a table; each visit gets a fresh instance (self), so restarting is free:
--   return {
--     world = { gravity = 500 },       -- moon.world for this visit: self.world (updated, drawn)
--     level = "forest",                 -- levels/forest.ldtk|.tmj|.lua into the world: self.level
--     camera = { follow = "player", zoom = 1, lookahead = 0.2 },  -- self.camera, bounded by the level
--     music = "music.forest", background = 0x1d2b53ff,
--     state = { score = 0 },            -- copied into self.state (saved with the game)
--     -- self.timer: timers/scripts for this visit (self.timer:after(2, fn), self.timer:script(fn))
--     load = function(self, args) end,  -- after the world and level are ready
--     update = function(self, dt) end,  -- before the world updates
--     late_update = function(self, dt) end,  -- after it (hit checks between moved entities)
--     draw = function(self) end,        -- world space, after the entities
--     hud = function(self) end,         -- screen space, after the world
--     ui = function(self) end,          -- ui layer: above everything, sharp text
--     exit = function(self) end,
--     modal = true,                     -- draw the scene below (pause menus, dialogs)
--     pausable = false,                 -- no pause menu on Esc (default: scenes with a world)
--   }

local M = {
  conf = {}, defs = {}, state = {}, data = {}, running = false, swallow = 0,
  last_play = nil, slot_list = { "slot1", "slot2", "slot3" },
}

-- ------------------------------------------------------------------ loading the game folder

local function run_file(path)
  local chunk, err = loadfile(path)
  if not chunk then error(err, 0) end
  return chunk()
end

local function list_lua(dir)
  local out = {}
  if not moon.fs.is_dir(dir) then return out end
  for _, e in ipairs(moon.fs.list(dir)) do
    if not e.dir then
      local name = e.name:match("^(.-)%.lua$")
      if name then out[#out + 1] = { name = name, path = dir .. "/" .. e.name } end
    end
  end
  return out
end

local function load_components()
  if not moon.fs.exists("components.lua") then return end
  local t = run_file("components.lua")
  local flags = t.flags or {}
  for name, defaults in pairs(t) do
    if name ~= "flags" then moon.world.component(name, defaults, flags[name]) end
  end
end

local function load_prefabs()
  for _, f in ipairs(list_lua("entities")) do
    local def = run_file(f.path)
    if type(def) ~= "table" then error(f.path .. " must return a prefab table", 0) end
    moon.world.prefab(f.name, def)
  end
end

local function load_systems()
  for _, f in ipairs(list_lua("systems")) do
    local def = run_file(f.path)
    if type(def) ~= "table" then error(f.path .. " must return a system table", 0) end
    moon.world.system(f.name, def)
  end
end

-- props/<name>.lua: prop kinds (moon.props), terrain/<name>.lua: terrain types (moon.terrain)
local function load_world_kinds()
  for _, f in ipairs(list_lua("props")) do
    local def = run_file(f.path)
    if type(def) ~= "table" then error(f.path .. " must return a prop kind table", 0) end
    moon.world.prop_kind(f.name, def)
  end
  for _, f in ipairs(list_lua("terrain")) do
    local def = run_file(f.path)
    if type(def) ~= "table" then error(f.path .. " must return a terrain type table", 0) end
    moon.world.terrain_type(f.name, def)
  end
end

local function load_data()
  if not moon.fs.is_dir("data") then return end
  for _, e in ipairs(moon.fs.list("data")) do
    if not e.dir then
      local name, ext = e.name:match("^(.-)%.(%a+)$")
      if name and (ext == "lua" or ext == "json") then
        M.data[name] = moon.data.load(name, "data/" .. e.name)
      end
    end
  end
  if next(moon.data.schemas) then moon.data.validate() end
end

local function load_locales()
  M.locales = {}
  if not moon.fs.is_dir("locale") then return end
  for _, e in ipairs(moon.fs.list("locale")) do
    local lang, ext = e.name:match("^(.-)%.(%a+)$")
    if lang and (ext == "lua" or ext == "json") then
      moon.locale.load(lang, "locale/" .. e.name)
      M.locales[#M.locales + 1] = lang
    end
  end
  table.sort(M.locales)
end

local function load_theme()
  if moon.fs.exists("ui/theme.lua") then
    local t = run_file("ui/theme.lua")
    for k, v in pairs(t or {}) do
      if k == "hud" then
        for hk, hv in pairs(v) do moon.hud.style[hk] = hv end
      elseif k == "screens" then
        for sk, sv in pairs(v) do moon.screens.style[sk] = sv end
      else
        moon.ui.theme[k] = v
      end
    end
  end
end

---The definition of a scene or screen: scenes/<name>.lua, ui/<name>.lua, then built-in screens.
function M.def(name)
  local d = M.defs[name]
  if d then return d end
  for _, dir in ipairs({ "scenes", "ui" }) do
    local p = dir .. "/" .. name .. ".lua"
    if moon.fs.exists(p) then
      d = run_file(p)
      if type(d) ~= "table" then error(p .. " must return a scene table", 0) end
      break
    end
  end
  d = d or moon.screens[name]
  if not d then error("app: no scene '" .. tostring(name) .. "' (scenes/" .. tostring(name) .. ".lua)", 2) end
  M.defs[name] = d
  return d
end

local function scene_exists(name)
  return moon.fs.exists("scenes/" .. name .. ".lua") or moon.fs.exists("ui/" .. name .. ".lua") or moon.screens[name] ~= nil
end

-- ------------------------------------------------------------------ scene instances

local function resolve_target(inst, what)
  if type(what) == "function" then return what(inst) end
  if type(what) == "table" then return what end
  local w = inst.world
  if not w then return nil end
  -- the followed entity is looked up once and kept while it lives (find() scans the world)
  local cached = inst._follow
  if cached and inst._follow_what == what and not cached._dead and w.by_id[cached.id] == cached then
    return cached
  end
  local e = w:find(what)
  inst._follow, inst._follow_what = e, what
  return e
end

local function shake_scale() return moon.prefs.get("access.shake", 1) end

local function setup(inst)
  if M.pending_go and M.pending_go.inst == inst then M.pending_go = nil end
  local def = inst.def
  local args = inst.args
  local restore = args._restore
  -- timers and scripts that live as long as this visit (moon.scene updates them)
  inst.timer = inst._scene.timer
  if def.world then
    inst.world = moon.world.new(type(def.world) == "table" and def.world or {})
  end
  if def.level then
    local src = type(def.level) == "function" and def.level(inst) or def.level
    local opts = {}
    for k, v in pairs(def.level_opts or {}) do opts[k] = v end
    opts.skip_entities = restore ~= nil and restore.world ~= nil
    inst.level = moon.level.load(inst.world, src, opts)
  end
  inst.state = (restore and restore.state) or (def.state and moon.pack.copy(def.state)) or {}
  if restore and restore.world and inst.world then
    inst.world:load(restore.world)
  elseif def.worldgen and inst.world then
    -- a generated world: worldgen = spec table, or function(inst, args) returning one;
    -- the seed comes from args.seed, spec.seed or moon.seed; the result is inst.gen (spawn, regions)
    local spec = type(def.worldgen) == "function" and def.worldgen(inst, args) or def.worldgen
    local seed = args.seed or spec.seed or moon.seed or 1
    inst.gen = moon.worldgen.generate(inst.world, spec, seed)
    inst.state.seed = seed
    inst.state.spawn = inst.gen.spawn
  end
  if def.camera ~= false and (def.camera or inst.world) then
    local copts = type(def.camera) == "table" and def.camera or {}
    inst.camera = moon.camera.new(copts)
    inst.camera.max_shake = (inst.camera.max_shake or 8) * shake_scale()
    if inst.level and copts.bounds ~= false then
      inst.camera:set_bounds(0, 0, inst.level.width, inst.level.height)
    elseif inst.world and inst.world.terrain and copts.bounds ~= false then
      local w, h = inst.world.terrain:pixel_size()
      inst.camera:set_bounds(0, 0, w, h)
    end
    local target = copts.follow and resolve_target(inst, copts.follow)
    if target then inst.camera:look_at(target.x, target.y - (copts.lift or 0)) end
  end
  local dbg = package.loaded["moon.debug"]
  if dbg and inst.world then dbg.world(inst.world, inst.camera) end
  if def.music then moon.bgm.play(moon.assets.music(def.music), { fade = def.music_fade or 0.8 }) end
  if def.preload then moon.assets.preload(def.preload) end
  if inst.world then
    -- retry starts this scene fresh: same arguments, without the saved world it may have come from
    local fresh = {}
    for k, v in pairs(args) do if k ~= "_restore" then fresh[k] = v end end
    M.last_play = { name = inst._name, args = fresh }
  end
  if def.load then def.load(inst, args) end
end

local function update(inst, dt)
  local def = inst.def
  local editor = package.loaded["moon.editor"]
  if editor and editor.open and inst.world then
    if editor.frozen() then
      if inst.camera then inst.camera:update(dt) end
      return
    end
    dt = dt * editor.time_scale()
  end
  local feel = package.loaded["moon.feel"]
  local wdt = feel and feel.dt(dt) or dt
  local pausable = def.pausable
  if pausable == nil then pausable = inst.world ~= nil end
  if pausable and moon.input.pressed("pause") and not moon.scene.transitioning() then
    moon.input.consume("pause")
    M.push("pause")
    return
  end
  if def.update then def.update(inst, wdt) end
  if inst.world and not (feel and feel.world_frozen()) then inst.world:update(wdt) end
  if def.late_update then def.late_update(inst, wdt) end
  local effects = package.loaded["moon.effects"]
  if effects and inst.world then effects.update(wdt) end
  local cam = inst.camera
  if cam then
    local copts = type(def.camera) == "table" and def.camera or {}
    local target = copts.follow and resolve_target(inst, copts.follow)
    if target then
      local v = target.vel
      cam:follow(target.x, target.y - (copts.lift or 0), v and v.x, v and v.y)
    end
    cam:update(dt)
    -- large worlds: the camera keeps its surroundings awake
    local w = inst.world
    if w and w.space then
      local pts = inst._cam_points or {}
      inst._cam_points = pts
      pts[1], pts[2] = cam.x, cam.y
      w:set_anchor_points(pts)
    end
  end
end

local function draw(inst, alpha)
  local def = inst.def
  local g = moon.gfx
  local bg = def.background or (inst.level and inst.level.background) or M.conf.background
  if bg and not def.modal then g.clear(bg) end
  local cam = inst.camera
  local feel = package.loaded["moon.feel"]
  if cam then
    local z = cam.zoom
    if feel then cam.zoom = z * feel.zoom_factor() end
    cam:attach(alpha)
    cam.zoom = z
    if feel then
      local kx, ky = feel.offset()
      local s = shake_scale()
      g.translate(kx * s, ky * s)
    end
  end
  if def.draw_back then def.draw_back(inst) end
  if inst.level then inst.level:draw(cam) end
  if inst.world then
    if cam and inst.world.space then inst.world.view = cam:visible(0) end
    inst.world:draw()
  end
  local effects = package.loaded["moon.effects"]
  if effects and inst.world then effects.draw() end
  if def.draw then def.draw(inst) end
  local editor = package.loaded["moon.editor"]
  if editor and inst.world then editor.draw_world() end
  if feel then
    feel.draw_ghosts()
    feel.draw_popups()
  end
  if cam then cam:detach() end
  if def.hud then def.hud(inst) end
end

local function adapter(inst)
  local a = {
    inst = inst, draw_below = inst.def.modal, update_below = false,
    enter = function() setup(inst) end,
    exit = function()
      if inst.def.exit then inst.def.exit(inst) end
      local effects = package.loaded["moon.effects"]
      if effects and inst.world then effects.clear() end
      local dbg = package.loaded["moon.debug"]
      if inst.world and dbg and dbg.unworld then dbg.unworld(inst.world) end
    end,
    pause = function() if inst.def.on_pause then inst.def.on_pause(inst) end end,
    resume = function()
      if inst.def.on_resume then inst.def.on_resume(inst) end
      M.swallow_input()
    end,
    update = function(dt) update(inst, dt) end,
    draw = function(alpha) draw(inst, alpha) end,
  }
  inst._scene = a
  return a
end

local function instantiate(name, args)
  local def = M.def(name)
  return setmetatable({ _name = name, args = args or {}, def = def }, { __index = def })
end

---The instance of the scene on top of the stack (or the topmost one with a world when `play`).
function M.current(play)
  local stack = moon.scene.stack
  for i = #stack, 1, -1 do
    local inst = stack[i].inst
    if inst and (not play or inst.world) then return inst end
  end
end

---The world of the current gameplay scene.
function M.world()
  local inst = M.current(true)
  return inst and inst.world
end

-- ------------------------------------------------------------------ navigation

---Ignore action presses for a couple of ticks (after a menu closes, so its last press does not
---reach the game).
function M.swallow_input() M.swallow = 2 end

---Replace everything with scene `name` (args reach load(self, args)). opts.transition: "fade" (default),
---"wipe", "circle", "none".
---Calling it again for the same scene while its transition runs does nothing (the old scene keeps
---updating during the fade, so "if dead then go('gameover')" in update is fine).
function M.go(name, args, opts)
  opts = opts or {}
  local pending = M.pending_go
  if pending and pending.name == name and moon.scene.transitioning() then return pending.inst end
  while moon.scene.depth() > 1 do moon.scene.pop() end
  local inst = instantiate(name, args)
  M.pending_go = { name = name, inst = inst }
  moon.scene.switch(adapter(inst), { transition = opts.transition or M.conf.transition or "fade", duration = opts.duration })
  return inst
end

---Open a scene on top (menus, dialogs); the one below pauses.
function M.push(name, args)
  local inst = instantiate(name, args)
  moon.scene.push(adapter(inst))
  return inst
end

function M.back()
  moon.scene.pop()
  M.swallow_input()
end

function M.back_or_title()
  if moon.scene.depth() > 1 then M.back() else M.go_title() end
end

function M.go_title()
  if scene_exists("title") and M.conf.title_screen ~= false then M.go("title") else M.new_game() end
end

---Start the game from scratch (conf.state is copied into moon.app.state).
function M.new_game()
  M.state = moon.pack.copy(M.conf.state or {})
  M.go(M.conf.start or "play")
end

---Visit the last gameplay scene again with the same arguments (fresh instance).
function M.retry()
  local lp = M.last_play
  if lp then M.go(lp.name, lp.args) else M.new_game() end
end

function M.restart() M.retry() end

-- ------------------------------------------------------------------ saves

function M.saves_enabled() return M.conf.saves ~= false and M.current(true) ~= nil end

function M.slot_names(mode)
  local out = {}
  if mode == "load" and moon.save.exists("autosave") then out[1] = "autosave" end
  for _, s in ipairs(M.slot_list) do out[#out + 1] = s end
  return out
end

---Everything a save holds: the gameplay scene, its world and state, and moon.app.state.
function M.collect()
  local inst = M.current(true)
  if not inst then return nil end
  local args = {}
  for k, v in pairs(inst.args) do if k ~= "_restore" then args[k] = v end end
  return {
    scene = inst._name, args = args, state = inst.state, app_state = M.state,
    world = inst.world and inst.world:save() or nil,
  }
end

function M.save_game(slot)
  local inst = M.current(true)
  local ok, err = moon.save.write(slot, { scene = inst and inst._name, scene_title = inst and inst.def.title })
  if not ok then moon.sys.log("warn", "save failed: " .. tostring(err)) end
  return ok
end

function M.load_game(slot)
  M.pending = nil
  local ok, err = moon.save.read(slot)
  if not ok or not M.pending then
    moon.sys.log("warn", "load failed: " .. tostring(err))
    return false
  end
  local d = M.pending
  M.pending = nil
  M.state = d.app_state or {}
  local args = d.args or {}
  args._restore = d
  M.go(d.scene, args)
  return true
end

function M.can_continue()
  if M.conf.saves == false then return false end
  for _, s in ipairs(M.slot_names("load")) do if moon.save.exists(s) then return true end end
  return false
end

function M.continue_game()
  local best, best_t
  for _, s in ipairs(M.slot_names("load")) do
    local meta, t = moon.save.peek(s)
    if meta and (not best_t or (t or 0) > best_t) then best, best_t = s, t or 0 end
  end
  if best then M.load_game(best) end
end

---Write the autosave slot (call at checkpoints).
function M.autosave() return M.save_game("autosave") end

-- ------------------------------------------------------------------ settings

function M.set_volume(bus, v)
  moon.audio.set_volume(bus, v)
  moon.prefs.set("audio." .. bus, v)
end

function M.set_fullscreen(on)
  moon.sys.fullscreen(on)
  moon.prefs.set("fullscreen", on)
end

local language_names = { en = "English", zh = "中文", ja = "日本語", ko = "한국어", fr = "Français", de = "Deutsch", es = "Español", ru = "Русский", pt = "Português" }

function M.languages()
  if M.locales and #M.locales > 0 then return M.locales end
  return { "en", "zh" }
end

function M.language_name(code) return language_names[code] or code end

function M.set_language(lang)
  moon.prefs.set("lang", lang)
  if M.locales and #M.locales > 0 then moon.locale.set(lang) end
end

---Readable name of an action (locale "action.<name>", conf.action_names, built-in texts).
function M.action_label(action)
  local loc = package.loaded["moon.locale"]
  if loc and loc.has("action." .. action) then return loc.t("action." .. action) end
  if M.conf.action_names and M.conf.action_names[action] then return M.conf.action_names[action] end
  local s = moon.screens.t("action." .. action)
  if s ~= "action." .. action then return s end
  return (action:gsub("_", " "):gsub("^%l", string.upper))
end

local function apply_settings()
  for _, bus in ipairs({ "master", "music", "sfx" }) do
    local v = moon.prefs.get("audio." .. bus)
    if v then moon.audio.set_volume(bus, v) end
  end
  if moon.prefs.get("fullscreen") and not moon.web and not moon.headless then moon.sys.fullscreen(true) end
  local lang = moon.prefs.get("lang") or M.conf.lang
  if lang and M.locales and #M.locales > 0 then
    moon.locale.set(lang)
    moon.locale.fallback = moon.locale.fallback or M.locales[1]
  end
end

-- ------------------------------------------------------------------ boot and per-frame hooks

---Read the game folder and start. moon.boot calls this when there is no main.lua, or when
---conf.app = true (main.lua then only adds glue).
---Read the folders (assets index, components, prefabs, systems, data, locales, theme) without
---starting any scene: what boot() does first, and what `moon2d test` gives a game's tests.
function M.load()
  M.conf = moon.conf or {}
  moon.assets.scan()
  load_components()
  load_prefabs()
  load_systems()
  load_world_kinds()
  load_data()
  load_locales()
  load_theme()
end

function M.boot()
  M.load()
  M.running = true
  moon.controls.defaults(M.conf.controls)
  apply_settings()
  moon.save.version = M.conf.save_version or moon.save.version
  moon.save.provider("app", M.collect, function(d) M.pending = d end)
  if not rawget(moon, "hash") then
    moon.hash = function()
      local w = M.world()
      return w and w:hash() or 0
    end
  end

  -- hot reload: come back to the same scene with the same world
  local saved = moon.state._app
  moon.state._app = nil
  if saved and saved.scene and scene_exists(saved.scene) then
    M.state = saved.app_state or {}
    local args = saved.args or {}
    args._restore = saved
    M.go(saved.scene, args, { transition = "none" })
    return
  end

  local args = moon.sys.args()
  local first = args[1]
  if first and first:match("^[%w_]+$") and scene_exists(first) then
    M.state = moon.pack.copy(M.conf.state or {})
    M.go(first, nil, { transition = "none" })
    return
  end
  if M.conf.preload then
    moon.assets.preload(M.conf.preload)
    M.go("loading", { next = M.conf.title_screen ~= false and scene_exists("title") and "title" or (M.conf.start or "play") }, { transition = "none" })
    return
  end
  if M.conf.title_screen ~= false then
    M.go("title", nil, { transition = "none" })
  else
    M.new_game()
  end
end

---Before the VM is replaced (hot reload): keep the gameplay scene and its world in moon.state.
function M.persist()
  if not M.running then return end
  local d = M.collect()
  if d then moon.state._app = d end
end

function M.update(dt)
  if not M.running then return end
  if M.swallow > 0 then
    M.swallow = M.swallow - 1
    for _, a in ipairs(moon.input.actions()) do moon.input.consume(a) end
  end
  moon.hud.update(dt)
  local editor = package.loaded["moon.editor"]
  if editor then editor.update() end
end

function M.frame()
  if not M.running then return end
  if moon.assets.loading() then moon.assets.update() end
end

---Draw ui(self) of the visible scenes and the HUD messages in the ui layer.
function M.overlay()
  if not M.running then return end
  local g = moon.gfx
  g.ui_begin()
  local stack = moon.scene.stack
  local first = #stack
  while first > 1 and stack[first].draw_below do first = first - 1 end
  for i = math.max(first, 1), #stack do    -- (empty while the first scene fades in)
    local inst = stack[i].inst
    if inst and inst.def.ui then inst.def.ui(inst) end
    -- messages belong to the game scene: modal screens above it cover them
    if i == first then moon.hud.draw_messages() end
  end
  local editor = package.loaded["moon.editor"]
  if editor then editor.ui() end
  g.ui_end()
end

return M
