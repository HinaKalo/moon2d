-- moon.data — game data tables (items, enemies, levels) from JSON or Lua, validated on load.
--
--   moon.data.schema("items", {
--     id = "string", name = "string", price = "number?", kind = { "weapon", "potion" },
--     effects = "table?",
--   })
--   local items = moon.data.load("items", "data/items.json")     -- list or map, keyed by id
--   local sword = moon.data.get("items", "sword")
--   moon.data.ref("enemies", "drops", "items")   -- check that every enemy.drops[i] is an item id
--   local problems = moon.data.validate()        -- list of strings (also logged)
--
-- Field types: "string" "number" "integer" "boolean" "table" "function" "any"; a trailing "?" makes a
-- field optional; a list of strings is an enum.

local M = { tables = {}, schemas = {}, refs = {}, sources = {} }

function M.schema(name, fields) M.schemas[name] = fields end

local function check_value(v, spec)
  if type(spec) == "table" then
    for _, opt in ipairs(spec) do if v == opt then return true end end
    return false, "one of " .. table.concat(spec, ", ")
  end
  local optional = spec:sub(-1) == "?"
  local t = optional and spec:sub(1, -2) or spec
  if v == nil then return optional, "required " .. t end
  if t == "any" then return true end
  if t == "integer" then return math.type(v) == "integer" or (type(v) == "number" and v == math.floor(v)), "integer" end
  return type(v) == t, t
end

local function validate_table(name)
  local problems = {}
  local schema = M.schemas[name]
  local tbl = M.tables[name]
  if not tbl then return problems end
  if schema then
    for id, row in pairs(tbl) do
      for field, spec in pairs(schema) do
        local ok, want = check_value(row[field], spec)
        if not ok then
          problems[#problems + 1] = ("%s[%s].%s: expected %s, got %s"):format(name, tostring(id), field, want, type(row[field]) == "nil" and "nil" or tostring(row[field]))
        end
      end
    end
  end
  return problems
end

---Load a table from a path (JSON or .lua returning a table) or use a given table. Lists are keyed by
---their `id` field. Returns the keyed table.
function M.load(name, src)
  local t = src
  if type(src) == "string" then
    M.sources[name] = src
    if src:match("%.lua$") then t = assert(loadfile(src))() else t = moon.json.read(src) end
  end
  local keyed = {}
  if t[1] ~= nil then
    for i, row in ipairs(t) do
      local id = row.id or i
      if keyed[id] ~= nil then error(("data '%s': duplicate id '%s'"):format(name, tostring(id)), 2) end
      keyed[id] = row
    end
  else
    for id, row in pairs(t) do
      if type(row) == "table" and row.id == nil then row.id = id end
      keyed[id] = row
    end
  end
  M.tables[name] = keyed
  local problems = validate_table(name)
  for _, p in ipairs(problems) do moon.sys.log("warn", "data: " .. p) end
  return keyed
end

function M.reload()
  for name, src in pairs(M.sources) do M.load(name, src) end
end

function M.get(name, id)
  local t = M.tables[name]
  if not t then error("data: no table '" .. tostring(name) .. "'", 2) end
  return t[id]
end

---Rows of a table sorted by id (stable iteration order).
---Like get, but nil (no error) when the table is not loaded.
function M.find(name, id)
  local t = M.tables[name]
  return t and t[id]
end

function M.list(name)
  local t = M.tables[name] or {}
  local out = {}
  for _, row in pairs(t) do out[#out + 1] = row end
  table.sort(out, function(a, b) return tostring(a.id) < tostring(b.id) end)
  return out
end

---Declare that table[field] (an id or a list of ids) refers to rows of `target`.
function M.ref(name, field, target)
  M.refs[#M.refs + 1] = { name = name, field = field, target = target }
end

---Validate schemas and references. Returns a list of problems (empty when fine).
function M.validate()
  local problems = {}
  for name in pairs(M.tables) do
    for _, p in ipairs(validate_table(name)) do problems[#problems + 1] = p end
  end
  for _, r in ipairs(M.refs) do
    local src, dst = M.tables[r.name], M.tables[r.target]
    if src and dst then
      for id, row in pairs(src) do
        local v = row[r.field]
        local list = type(v) == "table" and v or { v }
        for _, ref in ipairs(list) do
          local key = type(ref) == "table" and ref.id or ref
          if key ~= nil and dst[key] == nil then
            problems[#problems + 1] = ("%s[%s].%s: unknown %s id '%s'"):format(r.name, tostring(id), r.field, r.target, tostring(key))
          end
        end
      end
    end
  end
  table.sort(problems)
  for _, p in ipairs(problems) do moon.sys.log("warn", "data: " .. p) end
  return problems
end

return M
