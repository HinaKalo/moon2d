-- moon/boot.lua — the Lua half of the main loop. The native side calls the moon._* hooks below
-- in this order every frame:  _tick(dt) x N, _frame(dt), _draw(alpha), _overlay().
-- Game callbacks (all optional): moon.load(args), moon.update(dt), moon.frame(dt), moon.draw(alpha),
-- moon.overlay(), moon.quit(), moon.reload(state).

-- Runtime modules load on first use: moon.tween, moon.ui, moon.scene ... (see runtime/moon/*.lua)
local runtime_modules = {}
setmetatable(moon, {
  __index = function(t, k)
    if type(k) ~= "string" or k:sub(1, 1) == "_" then return nil end
    if runtime_modules[k] == false then return nil end
    local ok, mod = pcall(require, "moon." .. k)
    if not ok then
      if tostring(mod):find("no file 'moon/" .. k .. ".lua'", 1, true) then
        runtime_modules[k] = false
        return nil
      end
      error(mod, 2)
    end
    rawset(t, k, mod)
    return mod
  end,
})

math.randomseed(moon.seed or 0)

-- moon.state survives hot reloads (serialized when the VM is replaced).
moon.state = moon.state or {}

-- conf.lua as a table (the engine reads its own fields natively; games and moon.app read the rest)
do
  moon.conf = {}
  if moon.fs.exists("conf.lua") then
    local chunk = loadfile("conf.lua")
    local ok, t = pcall(chunk or function() end)
    if ok and type(t) == "table" then moon.conf = t end
  end
end

-- shortcuts for the world registries: moon.prefab(name, def), moon.component(...), moon.system(...)
for _, name in ipairs({ "prefab", "component", "system" }) do
  moon[name] = function(...) return require("moon.world")[name](...) end
end

local function call(name, ...)
  local f = rawget(moon, name)
  if f then return f(...) end
end

-- Mods: mods/<name>/ folders (optionally with mod.lua = { name, version, order, enabled, author })
-- are mounted over the game in order, so their files override and extend the game's. The player
-- turns them on and off in the settings (prefs "mods.<folder>"); a change applies on restart.
moon.mods = {}
local function mount_mods()
  if not moon.fs.is_dir("mods") then return end
  local list = {}
  for _, e in ipairs(moon.fs.list("mods")) do
    if e.dir then
      local path = "mods/" .. e.name
      local info = { id = e.name, name = e.name, order = 0, path = path }
      if moon.fs.exists(path .. "/mod.lua") then
        local chunk = loadfile(path .. "/mod.lua")
        local ok, t = pcall(chunk or function() end)
        if ok and type(t) == "table" then for k, v in pairs(t) do info[k] = v end end
      end
      local pref = moon.prefs.get("mods." .. e.name)
      if pref == nil then info.active = info.enabled ~= false else info.active = pref end
      list[#list + 1] = info
    end
  end
  table.sort(list, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    return a.id < b.id
  end)
  for _, info in ipairs(list) do
    if info.active then
      local ok, err = moon.fs.mount(info.path)
      if not ok then moon.sys.log("warn", "mod " .. info.id .. ": " .. tostring(err)) end
    end
    moon.mods[#moon.mods + 1] = info
  end
end

-- A game is main.lua (callbacks), or folders run by moon.app (no main.lua, or conf.app = true).
local function start_game(reloading)
  if not reloading then mount_mods() end
  local has_main = moon.fs.exists("main.lua")
  if has_main then require("main") end
  local use_app = not has_main or moon.conf.app == true
  if use_app then require("moon.app").boot() end
  if reloading and rawget(moon, "reload") then
    moon.reload(moon.state)
  else
    call("load", moon.sys.args())
  end
end

function moon._load()
  -- moon2d serve: the lobby runs in the main VM, rooms in their own VMs
  if moon._serve then
    require("moon.server").start(moon._serve)
    return
  end
  if moon._room then
    require("moon.server").room_main(moon._room)
    return
  end
  -- moon2d check / locale / test: a tool runs instead of the game
  if moon._tool then
    local problems = require("moon.tools").run(moon._tool, moon.sys.args())
    moon.sys.quit((problems or 0) > 0 and 1 or 0)
    return
  end
  -- the debug overlay (F1 stats, ` console, F3 shapes...) is on unless conf.debug = false
  if moon.debug_enabled then require("moon.debug") end
  if moon._saved_state then
    local ok, restored = pcall(load("return " .. moon._saved_state, "saved_state", "t", {}))
    if ok and type(restored) == "table" then moon.state = restored end
    moon._saved_state = nil
    start_game(true)
    return
  end
  start_game(false)
end

-- Runtime modules that advance automatically every tick, in this order, once they are loaded
-- (whether through moon.<name> or require("moon.<name>")).
local ticked = { "moon.app", "moon.feel", "moon.timer", "moon.tween", "moon.cutscene", "moon.scene", "moon.online" }
local loaded = package.loaded

function moon._tick(dt)
  local prof = loaded["moon.prof"]
  if prof then prof.phase_begin("tick") end
  for i = 1, #ticked do
    local m = loaded[ticked[i]]
    if m then m.update(dt) end
  end
  call("update", dt)
  if rawget(moon, "hash") and moon.sys.tick() % 60 == 0 then
    moon.input.record_hash(moon.hash())
  end
  if prof then prof.phase_end("tick") end
end

function moon._frame(dt)
  local app = loaded["moon.app"]
  if app then app.frame(dt) end
  call("frame", dt)
end

function moon._draw(alpha)
  local prof = loaded["moon.prof"]
  if prof then prof.phase_begin("draw") end
  local scene = loaded["moon.scene"]
  if scene then scene.draw(alpha) end
  call("draw", alpha)
  if prof then prof.phase_end("draw") end
end

function moon._overlay()
  local prof = loaded["moon.prof"]
  if prof then prof.phase_begin("overlay") end
  local app = loaded["moon.app"]
  if app then app.overlay() end
  call("overlay")
  local dbg = loaded["moon.debug"]
  if dbg then dbg.overlay() end
  if prof then
    prof.phase_end("overlay")
    prof.draw()
  end
end

function moon._quit()
  call("quit")
end

-- Serialize moon.state for hot reload (plain data only: tables, strings, numbers, booleans).
local function serialize(v, seen, depth)
  local t = type(v)
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "0" end
    return string.format("%.17g", v)
  elseif t == "string" then
    return string.format("%q", v)
  elseif t == "boolean" then
    return tostring(v)
  elseif t == "table" then
    if seen[v] or depth > 64 then return "nil" end
    seen[v] = true
    local parts = {}
    for k, val in pairs(v) do
      local ks
      if type(k) == "string" or type(k) == "number" or type(k) == "boolean" then
        ks = "[" .. serialize(k, seen, depth + 1) .. "]"
        local vs = serialize(val, seen, depth + 1)
        if vs ~= "nil" then parts[#parts + 1] = ks .. "=" .. vs end
      end
    end
    seen[v] = nil
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return "nil"
end
moon._serialize = serialize

function moon._serialize_state()
  local app = loaded["moon.app"]
  if app then pcall(app.persist) end
  return serialize(moon.state, {}, 0)
end
