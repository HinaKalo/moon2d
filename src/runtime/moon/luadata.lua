-- moon.luadata — plain data as readable Lua source ("return { ... }"), for files that tools write
-- back (the editor, locale import): keys sorted, identifier keys bare, short lists on one line.
--
--   moon.fs.write_game("data/items.lua", moon.luadata.encode(moon.app.data.items, { header = "-- items" }))
--   local t = moon.luadata.decode(text)          -- runs the chunk in an empty environment

local M = {}

local keywords = {}
for w in ("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"):gmatch("%a+") do
  keywords[w] = true
end

local function key_order(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then return ta == "number" end
  return a < b
end

local function scalar(v)
  local t = type(v)
  if t == "string" then return string.format("%q", v):gsub("\\\n", "\\n") end
  if t == "number" then
    if math.type(v) == "integer" then return tostring(v) end
    if v ~= v then return "0/0" end
    if v == math.huge then return "math.huge" end
    if v == -math.huge then return "-math.huge" end
    local s = string.format("%.14g", v)
    if not s:find("[%.eEn]") then s = s .. ".0" end
    return s
  end
  if t == "boolean" then return tostring(v) end
  return nil
end

local function is_list(t)
  local n = #t
  local count = 0
  for _ in pairs(t) do count = count + 1 end
  return count == n
end

local function encode(v, indent, depth, seen)
  local s = scalar(v)
  if s then return s end
  if type(v) ~= "table" then error("luadata: cannot write a " .. type(v), 0) end
  if seen[v] then error("luadata: cycle", 0) end
  if depth > 64 then error("luadata: nested too deeply", 0) end
  if next(v) == nil then return "{}" end
  seen[v] = true
  local pad = string.rep("  ", depth + 1)
  local parts = {}
  local list = is_list(v)
  local inline = list
  if list then
    for _, x in ipairs(v) do
      if type(x) == "table" then inline = false end
      parts[#parts + 1] = encode(x, indent, depth + 1, seen)
    end
  else
    -- a positional part first ({ "slime", x = 1 }), then the named fields
    local n = #v
    local nested = false
    for i = 1, n do
      if type(v[i]) == "table" then nested = true end
      parts[#parts + 1] = encode(v[i], indent, depth + 1, seen)
    end
    local keys = {}
    for k in pairs(v) do
      if not (math.type(k) == "integer" and k >= 1 and k <= n) then keys[#keys + 1] = k end
    end
    table.sort(keys, key_order)
    inline = #keys + n <= 4 and not nested
    for _, k in ipairs(keys) do
      local ks
      if type(k) == "string" and k:match("^[%a_][%w_]*$") and not keywords[k] then
        ks = k
      else
        ks = "[" .. (scalar(k) or error("luadata: cannot write a key of type " .. type(k), 0)) .. "]"
      end
      local val = v[k]
      if type(val) == "table" then inline = false end
      parts[#parts + 1] = ks .. " = " .. encode(val, indent, depth + 1, seen)
    end
  end
  seen[v] = nil
  local one = "{ " .. table.concat(parts, ", ") .. " }"
  if inline and #one + #pad < 100 then return one end
  return "{\n" .. pad .. table.concat(parts, ",\n" .. pad) .. ",\n" .. string.rep("  ", depth) .. "}"
end

---Lua source that returns `value`. opts.header: a comment block put first.
function M.encode(value, opts)
  opts = opts or {}
  local body = "return " .. encode(value, "  ", 0, {}) .. "\n"
  if opts.header then return opts.header .. "\n" .. body end
  return body
end

---Read data written by encode (or any data-only Lua chunk).
function M.decode(text, name)
  local chunk, err = load(text, "=" .. (name or "luadata"), "t", { math = { huge = math.huge } })
  if not chunk then error(err, 2) end
  return chunk()
end

return M
