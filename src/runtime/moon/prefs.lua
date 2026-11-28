-- moon.prefs — small persistent settings and records (settings.json in the save folder), written
-- whole on every change but merged, so one part of the game never wipes another's values.
--
--   local vol = moon.prefs.get("audio.music", 0.8)
--   moon.prefs.set("audio.music", 0.5)                 -- dotted keys make nested tables
--   moon.prefs.set({ lang = "zh", fullscreen = true })  -- several at once
--   if moon.prefs.best("level3.moves", 42, "min") then show("new record!") end
--   moon.prefs.best("highscore", score)                -- "max" by default; returns true when beaten

local M = { file = "settings.json" }

local data

local function load_all()
  if data then return data end
  data = {}
  local text = moon.fs.read_raw(M.file)
  if text and #text > 0 then
    local ok, v = pcall(moon.json.decode, text)
    if ok and type(v) == "table" then data = v end
  end
  return data
end

local function walk(key, create)
  local t = load_all()
  local parts = {}
  for p in key:gmatch("[^.]+") do parts[#parts + 1] = p end
  for i = 1, #parts - 1 do
    local nxt = t[parts[i]]
    if type(nxt) ~= "table" then
      if not create then return nil end
      nxt = {}
      t[parts[i]] = nxt
    end
    t = nxt
  end
  return t, parts[#parts]
end

local function write()
  -- server rooms share the save folder: their settings live in memory only
  if moon._room then return end
  local ok, err = pcall(moon.fs.write_raw, M.file, moon.json.encode(load_all(), true))
  if not ok then moon.sys.log("warn", "prefs: cannot write " .. M.file .. ": " .. tostring(err)) end
end

---Value at a dotted key, or `default`.
function M.get(key, default)
  local t, k = walk(key, false)
  if t == nil then return default end
  local v = t[k]
  if v == nil then return default end
  return v
end

---Set one key (dotted) or a table of key = value pairs, and write the file.
function M.set(key, value)
  if type(key) == "table" then
    for k, v in pairs(key) do
      local t, last = walk(k, true)
      t[last] = v
    end
  else
    local t, last = walk(key, true)
    t[last] = value
  end
  write()
end

---Record `value` under `key` if it beats the stored one ("max" or "min"). Returns true if it did.
function M.best(key, value, mode)
  local old = M.get(key)
  local better = old == nil or (mode == "min" and value < old) or (mode ~= "min" and value > old)
  if better then M.set(key, value) end
  return better, old
end

---Everything (a live table; call moon.prefs.save() after changing it directly).
function M.all() return load_all() end
function M.save() write() end

---Forget the cached copy (tests; the next read loads the file again).
function M.reset_cache() data = nil end

return M
