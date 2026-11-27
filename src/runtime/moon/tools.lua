-- moon.tools — command-line tools that run inside the game (headless), started by moon2d:
--   moon2d check <game>                       data, prefabs, scenes, levels, asset references, locales
--   moon2d locale <game> export [file.csv]    every translation key (and keys used in code) as CSV
--   moon2d locale <game> import [file.csv]    CSV back into locale/<lang>.lua (or .json)

local M = {}

local function lua_files(dir, out)
  out = out or {}
  if not moon.fs.is_dir(dir) then return out end
  for _, e in ipairs(moon.fs.list(dir)) do
    local p = dir == "" and e.name or (dir .. "/" .. e.name)
    if e.dir then
      if e.name ~= "assets" and e.name:sub(1, 1) ~= "." then lua_files(p, out) end
    elseif e.name:match("%.lua$") then
      out[#out + 1] = p
    end
  end
  return out
end

local function sources()
  local list = lua_files("")
  local texts = {}
  for _, p in ipairs(list) do
    -- without comments (examples in comments are not references)
    texts[p] = (moon.fs.read(p) or ""):gsub("%-%-%[%[.-%]%]", ""):gsub("%-%-[^\n]*", "")
  end
  return list, texts
end

-- ------------------------------------------------------------------ check

function M.check()
  local errors, warns, infos = {}, {}, {}
  local function err(fmt, ...) errors[#errors + 1] = fmt:format(...) end
  local function warn(fmt, ...) warns[#warns + 1] = fmt:format(...) end
  local function info(fmt, ...) infos[#infos + 1] = fmt:format(...) end
  local app = require("moon.app")
  app.conf = moon.conf

  -- load every folder the way moon.app does, reporting instead of stopping
  local function try(what, fn)
    local ok, e = pcall(fn)
    if not ok then err("%s: %s", what, tostring(e)) end
    return ok
  end
  local index = moon.assets.scan()
  try("components.lua", function()
    if moon.fs.exists("components.lua") then
      local t = assert(loadfile("components.lua"))()
      for name, d in pairs(t) do if name ~= "flags" then moon.world.component(name, d) end end
    end
  end)
  local prefab_files = {}
  for _, f in ipairs(lua_files("entities")) do
    local name = f:match("([^/]+)%.lua$")
    prefab_files[name] = true
    try(f, function()
      local def = assert(loadfile(f))()
      assert(type(def) == "table", "must return a table")
      moon.world.prefab(name, def)
    end)
  end
  for name in pairs(moon.world.prefabs) do
    try("prefab " .. name, function()
      local w = moon.world.new()
      w:spawn(name, { x = 0, y = 0 })
    end)
  end
  for _, f in ipairs(lua_files("systems")) do
    try(f, function() moon.world.system(f:match("([^/]+)%.lua$"), assert(loadfile(f))()) end)
  end
  if moon.fs.is_dir("data") then
    for _, e in ipairs(moon.fs.list("data")) do
      local name, ext = e.name:match("^(.-)%.(%a+)$")
      if name and (ext == "lua" or ext == "json") then try("data/" .. e.name, function() moon.data.load(name, "data/" .. e.name) end) end
    end
    for _, p in ipairs(moon.data.validate() or {}) do err("data: %s", p) end
  end

  -- scenes and their references
  for _, f in ipairs(lua_files("scenes")) do
    try(f, function()
      local def = assert(loadfile(f))()
      assert(type(def) == "table", "must return a scene table")
      if type(def.level) == "string" then
        local found = false
        for _, ext in ipairs({ ".lua", ".ldtk", ".tmj", ".json" }) do
          if moon.fs.exists("levels/" .. def.level .. ext) then found = true end
        end
        if not found and not moon.assets.has(def.level, "map") then err("%s: level '%s' not found", f, def.level) end
      end
      if def.music and not moon.assets.has(def.music, "music") then err("%s: music '%s' not in assets/music", f, def.music) end
      local follow = type(def.camera) == "table" and def.camera.follow
      if type(follow) == "string" and not moon.world.prefabs[follow] then
        local tagged = false
        for _, d in pairs(moon.world.prefabs) do
          for _, t in ipairs(d.tags or {}) do if t == follow then tagged = true end end
        end
        if not tagged then warn("%s: camera follows '%s', which is no prefab or tag", f, follow) end
      end
    end)
  end
  if moon.conf.start and not moon.fs.exists("scenes/" .. moon.conf.start .. ".lua") then
    err("conf.start = '%s' but there is no scenes/%s.lua", moon.conf.start, moon.conf.start)
  end

  -- levels: every entity / legend cell needs a prefab
  for _, f in ipairs(moon.fs.is_dir("levels") and moon.fs.list("levels") or {}) do
    local p = "levels/" .. f.name
    if not f.dir and (p:match("%.lua$") or p:match("%.ldtk$") or p:match("%.tmj$")) then
      try(p, function()
        local w = moon.world.new()
        local missing = {}
        local orig = moon.sys.log
        moon.sys.log = function(level, msg)
          if tostring(msg):match("^level:") then missing[#missing + 1] = msg else orig(level, msg) end
        end
        local ok, e = pcall(moon.level.load, w, p)
        moon.sys.log = orig
        if not ok then error(e, 0) end
        for _, m in ipairs(missing) do err("%s: %s", p, m:gsub("^level: ", "")) end
      end)
    end
  end

  -- asset references in the code, and assets nothing refers to
  local files, texts = sources()
  local all_text = table.concat((function()
    local t = {}
    for _, p in ipairs(files) do t[#t + 1] = texts[p] end
    return t
  end)(), "\n")
  local patterns = {
    { 'sprite%s*=%s*"([^"]+)"', "image" }, { 'assets%.image%("([^"]+)"', "image" },
    { 'assets%.play%("([^"]+)"', "sound" }, { 'assets%.sound%("([^"]+)"', "sound" },
    { 'assets%.music%("([^"]+)"', "music" },
    { 'effects%.play%("([^"]+)"', "anim" }, { 'assets%.anim%("([^"]+)"', "anim" },
    { 'assets%.font%("([^"]+)"', "font" },
  }
  for _, p in ipairs(files) do
    for _, pat in ipairs(patterns) do
      for key in texts[p]:gmatch(pat[1]) do
        if not key:find("[%%{]") and not moon.assets.has(key, pat[2]) and not moon.fs.exists(key) then
          err("%s: %s '%s' is not under assets/", p, pat[2], key)
        end
      end
    end
  end
  local unused = {}
  for key in pairs(index) do
    if not all_text:find(key, 1, true) then unused[#unused + 1] = key end
  end
  table.sort(unused)
  if #unused > 0 then info("assets no code names directly (%d): %s", #unused, table.concat(unused, ", ", 1, math.min(#unused, 20)) .. (#unused > 20 and ", ..." or "")) end

  -- locales: keys missing in some language, keys used in code missing everywhere
  local loc = M.locale_table()
  local langs = loc.langs
  for _, key in ipairs(loc.keys) do
    for _, lang in ipairs(langs) do
      if loc.values[lang][key] == nil then warn("locale %s: missing '%s'", lang, key) end
    end
  end
  for _, key in ipairs(loc.used_missing) do warn("locale: '%s' is used in code but no language defines it", key) end

  for _, m in ipairs(errors) do print("error: " .. m) end
  for _, m in ipairs(warns) do print("warn:  " .. m) end
  for _, m in ipairs(infos) do print("info:  " .. m) end
  print(("check: %d error(s), %d warning(s)"):format(#errors, #warns))
  return #errors
end

-- ------------------------------------------------------------------ locale

local function flatten(t, prefix, out)
  for k, v in pairs(t) do
    local key = prefix and (prefix .. "." .. k) or k
    if type(v) == "table" and not v.one and not v.other then flatten(v, key, out) else out[key] = v end
  end
  return out
end

---All translations: { langs, keys (sorted), values[lang][key], used_missing, files[lang] }.
function M.locale_table()
  local r = { langs = {}, keys = {}, values = {}, files = {}, used_missing = {} }
  local all = {}
  if moon.fs.is_dir("locale") then
    for _, e in ipairs(moon.fs.list("locale")) do
      local lang, ext = e.name:match("^(.-)%.(%a+)$")
      if lang and (ext == "lua" or ext == "json") then
        local p = "locale/" .. e.name
        local t = ext == "lua" and assert(loadfile(p))() or moon.json.read(p)
        r.values[lang] = flatten(t, nil, {})
        r.files[lang] = p
        r.langs[#r.langs + 1] = lang
        for k in pairs(r.values[lang]) do all[k] = true end
      end
    end
  end
  table.sort(r.langs)
  -- keys used in code: t("key"), locale.t("key"), text_key = "key"
  local files, texts = sources()
  local used = {}
  for _, p in ipairs(files) do
    for k in texts[p]:gmatch('[%.%s%(]t%("([%w_%.%-]+)"') do used[k] = true end
    for k in texts[p]:gmatch('text_key%s*=%s*"([%w_%.%-]+)"') do used[k] = true end
  end
  for k in pairs(used) do
    if not all[k] then r.used_missing[#r.used_missing + 1] = k end
  end
  table.sort(r.used_missing)
  for k in pairs(all) do r.keys[#r.keys + 1] = k end
  table.sort(r.keys)
  return r
end

local function csv_cell(s)
  s = tostring(s or "")
  if s:find('[,"\n\r]') then return '"' .. s:gsub('"', '""') .. '"' end
  return s
end

local function csv_parse(text)
  local rows, row, cell, i, n = {}, {}, {}, 1, #text
  local quoted = false
  while i <= n do
    local ch = text:sub(i, i)
    if quoted then
      if ch == '"' then
        if text:sub(i + 1, i + 1) == '"' then
          cell[#cell + 1] = '"'
          i = i + 1
        else
          quoted = false
        end
      else
        cell[#cell + 1] = ch
      end
    elseif ch == '"' then
      quoted = true
    elseif ch == "," then
      row[#row + 1] = table.concat(cell)
      cell = {}
    elseif ch == "\n" or ch == "\r" then
      if ch == "\r" and text:sub(i + 1, i + 1) == "\n" then i = i + 1 end
      row[#row + 1] = table.concat(cell)
      rows[#rows + 1] = row
      row, cell = {}, {}
    else
      cell[#cell + 1] = ch
    end
    i = i + 1
  end
  if #cell > 0 or #row > 0 then
    row[#row + 1] = table.concat(cell)
    rows[#rows + 1] = row
  end
  return rows
end
M.csv_parse = csv_parse

function M.locale_export(file)
  file = file or "locale/strings.csv"
  local loc = M.locale_table()
  local langs = loc.langs
  if #langs == 0 then langs = { "en" } end
  local lines = { "key," .. table.concat(langs, ",") }
  local keys = {}
  for _, k in ipairs(loc.keys) do keys[#keys + 1] = k end
  for _, k in ipairs(loc.used_missing) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local cells = { csv_cell(k) }
    for _, lang in ipairs(langs) do
      local v = loc.values[lang] and loc.values[lang][k]
      if type(v) == "table" then v = moon.json.encode(v) end
      cells[#cells + 1] = csv_cell(v)
    end
    lines[#lines + 1] = table.concat(cells, ",")
  end
  local ok, e = moon.fs.write_game(file, table.concat(lines, "\n") .. "\n")
  if not ok then error(e, 0) end
  print(("locale: %d keys x %d languages -> %s"):format(#keys, #langs, file))
  return 0
end

function M.locale_import(file)
  file = file or "locale/strings.csv"
  local text = moon.fs.read(file)
  if not text then error("cannot read " .. file, 0) end
  local rows = csv_parse(text)
  local header = table.remove(rows, 1)
  local loc = M.locale_table()
  for col = 2, #header do
    local lang = header[col]
    local t = {}
    local n = 0
    for _, r in ipairs(rows) do
      local v = r[col]
      if r[1] and r[1] ~= "" and v and v ~= "" then
        if v:sub(1, 1) == "{" then
          local ok, dv = pcall(moon.json.decode, v)
          if ok then v = dv end
        end
        t[r[1]] = v
        n = n + 1
      end
    end
    local path = loc.files[lang] or ("locale/" .. lang .. ".lua")
    local data = path:match("%.json$") and moon.json.encode(t, true) or moon.luadata.encode(t, { header = "-- " .. lang .. " (imported from " .. file .. ")" })
    local ok, e = moon.fs.write_game(path, data)
    if not ok then error(e, 0) end
    print(("locale: %s <- %d strings"):format(path, n))
  end
  return 0
end

---`moon2d test <game>`: every tests/*.lua with moon.test. Returns the number of failures.
function M.test()
  if not moon.fs.exists("main.lua") or moon.conf.app then require("moon.app").load() end
  return moon.test.run_dir("tests")
end

---Entry point used by moon.boot for `moon2d check|locale|test`. Returns the number of problems.
function M.run(name, args)
  if name == "check" then return M.check() end
  if name == "test" then return M.test() end
  if name == "locale" then
    local cmd = args[1]
    if cmd == "export" or cmd == "extract" then return M.locale_export(args[2]) end
    if cmd == "import" then return M.locale_import(args[2]) end
    error("usage: moon2d locale <game> export|import [file.csv]", 0)
  end
  error("unknown tool '" .. tostring(name) .. "'", 0)
end

return M
