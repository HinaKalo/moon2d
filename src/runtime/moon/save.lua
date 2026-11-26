-- moon.save — save slots built from providers, with versions and migrations.
--
--   moon.save.version = 2
--   moon.save.provider("player", function() return { hp = p.hp, x = p.x } end,
--                                function(d) p.hp, p.x = d.hp, d.x end)
--   moon.save.migration(1, function(data) data.player.hp = data.player.hp or 10 end)  -- v1 -> v2
--   moon.save.write("slot1", { title = "Forest", playtime = t })
--   local ok, err = moon.save.read("slot1")
--   for _, s in ipairs(moon.save.slots()) do print(s.name, s.meta.title) end
--
-- Files are JSON, written atomically with a checksum; a corrupt save falls back to the previous one.

local M = { version = 1, providers = {}, order = {}, migrations = {}, dir = "saves" }

---Register a part of the game state: save_fn() returns plain data, load_fn(data) restores it.
function M.provider(key, save_fn, load_fn)
  if not M.providers[key] then M.order[#M.order + 1] = key end
  M.providers[key] = { save = save_fn, load = load_fn }
end

---Register a migration that upgrades data saved with `from_version` to from_version + 1.
function M.migration(from_version, fn)
  M.migrations[from_version] = fn
end

local function path(slot) return M.dir .. "/" .. slot .. ".json" end

---Collect all providers into a table (without writing).
function M.collect(meta)
  local data = {}
  for _, key in ipairs(M.order) do data[key] = M.providers[key].save() end
  return {
    version = M.version,
    meta = meta or {},
    time = os.time(),
    data = data,
  }
end

---Write a slot. Returns true or false, error.
function M.write(slot, meta)
  local ok, doc = pcall(M.collect, meta)
  if not ok then return false, doc end
  local text = moon.json.encode(doc, true)
  return moon.fs.write_save(path(slot), text)
end

---Apply migrations to a decoded document in place.
function M.migrate(doc)
  local v = doc.version or 1
  while v < M.version do
    local m = M.migrations[v]
    if m then m(doc.data, doc) end
    v = v + 1
  end
  doc.version = v
  return doc
end

---Read a slot and hand each part to its provider. Returns true, meta or false, error.
function M.read(slot)
  local text, info = moon.fs.read_save(path(slot))
  if not text then return false, info end
  local ok, doc = pcall(moon.json.decode, text)
  if not ok then return false, "corrupt save: " .. tostring(doc) end
  if (doc.version or 1) > M.version then
    return false, ("save version %d is newer than the game (%d)"):format(doc.version, M.version)
  end
  M.migrate(doc)
  for _, key in ipairs(M.order) do
    local part = doc.data and doc.data[key]
    if part ~= nil then M.providers[key].load(part) end
  end
  return true, doc.meta, info == true
end

---Read only the metadata of a slot.
function M.peek(slot)
  local text = moon.fs.read_save(path(slot))
  if not text then return nil end
  local ok, doc = pcall(moon.json.decode, text)
  if not ok then return nil end
  return doc.meta, doc.time, doc.version
end

function M.exists(slot) return moon.fs.save_exists(path(slot)) end
function M.remove(slot) moon.fs.remove_save(path(slot)) end

---List slots: {name, meta, time} sorted by name.
function M.slots()
  local out = {}
  for _, f in ipairs(moon.fs.list_saves(M.dir)) do
    local name = f:match("^(.*)%.json$")
    if name then
      local meta, time = M.peek(name)
      out[#out + 1] = { name = name, meta = meta or {}, time = time }
    end
  end
  return out
end

-- ------------------------------------------------------------------ settings (plain, not slotted)
---Persist a small table of settings (volume, bindings, language...).
function M.settings_write(t)
  return moon.fs.write_raw("settings.json", moon.json.encode(t, true))
end

function M.settings_read(defaults)
  local text = moon.fs.read_raw("settings.json")
  local t = {}
  if text then
    local ok, v = pcall(moon.json.decode, text)
    if ok and type(v) == "table" then t = v end
  end
  for k, v in pairs(defaults or {}) do
    if t[k] == nil then t[k] = v end
  end
  return t
end

return M
