-- moon.controls — the default action set, rebinding that persists, and button prompts.
--
--   moon.controls.defaults()                 -- left/right/up/down, confirm, cancel, pause
--   moon.controls.defaults({ jump = { "space", "z", "pad:a" }, attack = { "x", "j", "pad:x" } })
--   moon.controls.prompt("jump")             -- "Space" or "A", whichever device was used last
--   moon.controls.rebind("jump", "key:k")    -- replaces the keyboard binding, saved in prefs
--   moon.controls.reset()                    -- back to the defaults
--
-- Saved bindings (prefs key "controls") override the defaults when defaults() runs. moon.app calls
-- defaults() with conf.controls at boot.

local M = { actions = {}, order = {} }

M.base = {
  left = { "left", "a", "pad:dpleft", "axis:leftx-" },
  right = { "right", "d", "pad:dpright", "axis:leftx+" },
  up = { "up", "w", "pad:dpup", "axis:lefty-" },
  down = { "down", "s", "pad:dpdown", "axis:lefty+" },
  confirm = { "enter", "space", "pad:a" },
  cancel = { "escape", "backspace", "pad:b" },
  pause = { "escape", "p", "pad:start" },
}
M.base_order = { "left", "right", "up", "down", "confirm", "cancel", "pause" }

local function copy_list(t)
  local out = {}
  for i, v in ipairs(t) do out[i] = v end
  return out
end

local function apply(action)
  moon.input.bind(action, M.actions[action])
end

---Bind the base actions plus `extra` (action = sources), then apply saved rebinds.
function M.defaults(extra)
  M.actions, M.order, M.initial = {}, {}, {}
  local function add(name, sources)
    if not M.actions[name] then M.order[#M.order + 1] = name end
    M.actions[name] = copy_list(sources)
    M.initial[name] = copy_list(sources)
  end
  for _, name in ipairs(M.base_order) do add(name, M.base[name]) end
  if extra then
    local names = {}
    for name in pairs(extra) do names[#names + 1] = name end
    table.sort(names)
    for _, name in ipairs(names) do add(name, extra[name]) end
  end
  local saved = moon.prefs.get("controls")
  if type(saved) == "table" then
    for name, sources in pairs(saved) do
      if M.actions[name] and type(sources) == "table" then M.actions[name] = copy_list(sources) end
    end
  end
  for _, name in ipairs(M.order) do apply(name) end
end

local function device_of(src)
  if src:match("^pad") or src:match("^axis") then return "gamepad" end
  if src:match("^mouse") then return "mouse" end
  return "keyboard"
end

---Replace the binding of `action` for the device of `source` (keyboard/mouse or gamepad); the other
---device's bindings stay, and so do analog sticks when a pad button is rebound.
function M.rebind(action, source)
  local list = M.actions[action]
  if not list then error("controls: unknown action '" .. tostring(action) .. "'", 2) end
  local pad_side = device_of(source) == "gamepad"
  local out = { source }
  for _, s in ipairs(list) do
    local other_side = (device_of(s) == "gamepad") ~= pad_side
    if s ~= source and (other_side or (pad_side and s:match("^axis"))) then out[#out + 1] = s end
  end
  M.actions[action] = out
  apply(action)
  M.save()
end

function M.save()
  local changed = {}
  for name, list in pairs(M.actions) do changed[name] = list end
  moon.prefs.set("controls", changed)
end

---Restore the default bindings (and forget the saved ones).
function M.reset()
  for name, list in pairs(M.initial or {}) do
    M.actions[name] = copy_list(list)
    apply(name)
  end
  moon.prefs.set("controls", {})
end

-- short labels for prompts
local key_labels = {
  space = "Space", enter = "Enter", escape = "Esc", backspace = "Bksp", tab = "Tab",
  left = "←", right = "→", up = "↑", down = "↓", left_shift = "Shift", right_shift = "Shift",
  left_control = "Ctrl", right_control = "Ctrl", left_alt = "Alt", right_alt = "Alt",
  shift = "Shift", ctrl = "Ctrl", alt = "Alt",
  zero = "0", one = "1", two = "2", three = "3", four = "4", five = "5", six = "6", seven = "7", eight = "8", nine = "9",
}
local pad_labels = {
  a = "A", b = "B", x = "X", y = "Y", lb = "LB", rb = "RB", lt = "LT", rt = "RT", start = "Start",
  back = "Back", select = "Select", guide = "Home", ls = "LS", rs = "RS",
  dpup = "D↑", dpdown = "D↓", dpleft = "D←", dpright = "D→",
}

---Readable label for a source like "key:space" or "pad:a".
function M.label(src)
  local dev, name = src:match("^(%a+)%d*:(.+)$")
  if not dev then dev, name = "key", src end
  if dev == "key" then
    return key_labels[name] or (#name == 1 and name:upper()) or (name:sub(1, 1):upper() .. name:sub(2):gsub("_", " "))
  elseif dev == "pad" then
    return pad_labels[name] or name
  elseif dev == "mouse" then
    return ({ left = "LMB", right = "RMB", middle = "MMB" })[name] or ("Mouse " .. name)
  elseif dev == "axis" then
    return "Stick"
  end
  return src
end

---Label of the first binding of `action` for the device used last (keyboard/mouse or gamepad).
function M.prompt(action)
  local list = M.actions[action] or moon.input.bindings(action) or {}
  local dev = moon.input.last_device()
  local want_pad = dev == "gamepad"
  for _, s in ipairs(list) do
    if (device_of(s) == "gamepad") == want_pad and not s:match("^axis") then return M.label(s) end
  end
  if list[1] then return M.label(list[1]) end
  return "?"
end

---All bindings of `action` as labels for one device ("keyboard" or "gamepad").
function M.labels(action, device)
  local out = {}
  for _, s in ipairs(M.actions[action] or {}) do
    local d = device_of(s)
    if (d == "gamepad") == (device == "gamepad") and not s:match("^axis") then out[#out + 1] = M.label(s) end
  end
  return out
end

return M
