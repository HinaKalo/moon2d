-- moon.locale — translated text by key, with {var} substitution and fallback language.
--
--   moon.locale.load("en", "locales/en.json")      -- or a Lua table
--   moon.locale.load("zh", "locales/zh.json")
--   moon.locale.set("zh")
--   moon.locale.t("greeting", { name = "Ada" })     -- "你好，{name}" -> "你好，Ada"
--   moon.locale.t("coins", { n = 3 })               -- plural: { one = "...", other = "..." }
--
-- Keys may be nested in the files ({ menu = { start = "Start" } } -> "menu.start").

local util = require("moon.util")

local M = { current = "en", fallback = "en", tables = {}, sources = {}, missing = {} }

local function flatten(t, prefix, out)
  for k, v in pairs(t) do
    local key = prefix and (prefix .. "." .. k) or k
    if type(v) == "table" and not (v.one or v.other) then
      flatten(v, key, out)
    else
      out[key] = v
    end
  end
  return out
end

---Load (or merge into) a language from a JSON/Lua file path or a table.
function M.load(lang, src)
  local t = src
  if type(src) == "string" then
    M.sources[lang] = M.sources[lang] or {}
    local known = false
    for _, p in ipairs(M.sources[lang]) do if p == src then known = true end end
    if not known then table.insert(M.sources[lang], src) end
    if src:match("%.lua$") then
      t = assert(loadfile(src))()
    else
      t = moon.json.read(src)
    end
  end
  M.tables[lang] = M.tables[lang] or {}
  flatten(t, nil, M.tables[lang])
end

---Re-read all files (useful after editing translations; also happens on hot reload).
function M.reload()
  local srcs = M.sources
  M.tables, M.sources = {}, {}
  for lang, list in pairs(srcs) do
    for _, p in ipairs(list) do M.load(lang, p) end
  end
end

function M.set(lang)
  M.current = lang
end

function M.languages()
  return util.keys(M.tables)
end

function M.has(key)
  local t = M.tables[M.current]
  return (t and t[key] ~= nil) or (M.tables[M.fallback] and M.tables[M.fallback][key] ~= nil) or false
end

---Translate `key`. vars fill {placeholders}; vars.n selects a plural form ({one=, other=}).
function M.t(key, vars)
  local t = M.tables[M.current]
  local v = t and t[key]
  if v == nil and M.fallback ~= M.current then
    local f = M.tables[M.fallback]
    v = f and f[key]
  end
  if v == nil then
    if not M.missing[key] then
      M.missing[key] = true
      moon.sys.log("warn", "locale: missing key '" .. key .. "' (" .. M.current .. ")")
    end
    return key
  end
  if type(v) == "table" then
    local n = vars and vars.n or 0
    v = (n == 1 and v.one) or (n == 0 and v.zero) or v.other or v.one or key
  end
  if vars then v = util.format(v, vars) end
  return v
end

setmetatable(M, { __call = function(_, key, vars) return M.t(key, vars) end })
return M
