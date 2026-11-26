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

local function call(name, ...)
  local f = rawget(moon, name)
  if f then return f(...) end
end

function moon._load()
  -- the debug overlay (F1 stats, ` console, F3 shapes...) is on unless conf.debug = false
  if moon.debug_enabled then require("moon.debug") end
  if moon._saved_state then
    local ok, restored = pcall(load("return " .. moon._saved_state, "saved_state", "t", {}))
    if ok and type(restored) == "table" then moon.state = restored end
    moon._saved_state = nil
    require("main")
    if rawget(moon, "reload") then
      moon.reload(moon.state)
    else
      call("load", moon.sys.args())
    end
    return
  end
  require("main")
  call("load", moon.sys.args())
end

-- Runtime modules that advance automatically every tick, in this order, once they are loaded
-- (whether through moon.<name> or require("moon.<name>")).
local ticked = { "moon.feel", "moon.timer", "moon.tween", "moon.cutscene", "moon.scene" }
local loaded = package.loaded

function moon._tick(dt)
  for i = 1, #ticked do
    local m = loaded[ticked[i]]
    if m then m.update(dt) end
  end
  call("update", dt)
  if rawget(moon, "hash") and moon.sys.tick() % 60 == 0 then
    moon.input.record_hash(moon.hash())
  end
end

function moon._frame(dt)
  call("frame", dt)
end

function moon._draw(alpha)
  local scene = loaded["moon.scene"]
  if scene then scene.draw(alpha) end
  call("draw", alpha)
end

function moon._overlay()
  call("overlay")
  local dbg = loaded["moon.debug"]
  if dbg then dbg.overlay() end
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
  return serialize(moon.state, {}, 0)
end
