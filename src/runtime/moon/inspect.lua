-- moon.inspect — readable string for any value (tables sorted by key, cycles marked).
--
--   print(moon.inspect(player))
--   print(moon.inspect(world_state, { depth = 2 }))

local function sort_keys(a, b)
  local ta, tb = type(a), type(b)
  if ta ~= tb then return ta < tb end
  if ta == "number" or ta == "string" then return a < b end
  return tostring(a) < tostring(b)
end

local function is_ident(s) return type(s) == "string" and s:match("^[%a_][%w_]*$") ~= nil end

local function inspect(v, opts, depth, seen, indent)
  local t = type(v)
  if t == "string" then return string.format("%q", v) end
  if t ~= "table" then return tostring(v) end
  if seen[v] then return "<cycle>" end
  if depth >= opts.depth then return "{...}" end
  seen[v] = true
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, sort_keys)
  local n = #v
  local parts = {}
  local pad = indent .. "  "
  for _, k in ipairs(keys) do
    local ks
    if math.type(k) == "integer" and k >= 1 and k <= n then
      ks = nil
    elseif is_ident(k) then
      ks = k
    else
      ks = "[" .. inspect(k, opts, depth + 1, seen, pad) .. "]"
    end
    local vs = inspect(v[k], opts, depth + 1, seen, pad)
    parts[#parts + 1] = ks and (ks .. " = " .. vs) or vs
  end
  seen[v] = nil
  local mt = getmetatable(v)
  local prefix = (mt and mt.__name) and ("<" .. tostring(mt.__name) .. ">") or ""
  if #parts == 0 then return prefix .. "{}" end
  local one = prefix .. "{ " .. table.concat(parts, ", ") .. " }"
  if #one <= opts.width then return one end
  return prefix .. "{\n" .. pad .. table.concat(parts, ",\n" .. pad) .. "\n" .. indent .. "}"
end

return setmetatable({}, {
  __call = function(_, v, opts)
    opts = opts or {}
    opts.depth = opts.depth or 8
    opts.width = opts.width or 80
    return inspect(v, opts, 0, {}, "")
  end,
})
