-- moon.assets — every file under assets/ by a logical key, loaded on first use.
--
--   assets/hero.png           image "hero"         moon.assets.image("hero")
--   assets/hero.aseprite      anim  "hero"         Aseprite source file, read directly (tags -> animations,
--                                                  a slice named "pivot" sets the origin)
--   assets/hero.json (+ png)  anim  "hero"         Aseprite export (tags -> animations)
--   assets/slime.anim.lua     anim  "slime"        { image = "slime", frame = { 16, 16 },
--                                                     anims = { idle = { from = 1, to = 4, fps = 6 } } }
--   assets/sfx/hit.wav        sound "sfx.hit"      moon.assets.play("sfx.hit", { pitch_var = 0.1 })
--   assets/music/forest.ogg   music "music.forest" moon.assets.music("music.forest")  (streamed)
--   assets/ui/pixel.ttf       font  "ui.pixel"     moon.assets.font("ui.pixel", 16)
--   assets/maps/forest.ldtk   map   "maps.forest"
--
-- moon.assets.preload({ "hero", "sfx.*" }) queues files; moon.assets.update() (called by moon.app
-- every frame) loads them within a time budget and moon.assets.progress() reports 0..1, which is
-- what the built-in loading screen shows. A missing key raises an error that names close matches.

-- generation changes whenever cached objects are dropped (entities cache resolved assets by it)
local M = { root = "assets", index = {}, cache = {}, queue = {}, queued = 0, done = 0, budget = 0.008, generation = 0 }

local kinds_by_ext = {
  png = "image", jpg = "image", jpeg = "image", bmp = "image", gif = "image", qoi = "image", tga = "image",
  wav = "sound", ogg = "sound", mp3 = "sound", flac = "sound", qoa = "sound", xm = "sound", mod = "sound",
  ttf = "font", otf = "font",
  ldtk = "map", tmj = "map",
  json = "json", lua = "lua", csv = "text", txt = "text",
  aseprite = "aseprite", ase = "aseprite",
}

local function add(key, kind, path)
  local e = M.index[key]
  if not e then
    e = {}
    M.index[key] = e
  end
  e[kind] = path
end

local function scan(dir, prefix)
  if not moon.fs.is_dir(dir) then return end
  for _, entry in ipairs(moon.fs.list(dir)) do
    local path = dir .. "/" .. entry.name
    if entry.dir then
      scan(path, prefix .. entry.name .. ".")
    else
      local base, ext = entry.name:match("^(.*)%.([^.]+)$")
      if base then
        ext = ext:lower()
        local kind = kinds_by_ext[ext]
        local key = prefix .. base
        if kind == "sound" and (prefix:match("^music%.") or prefix:match("%.music%.")) then kind = "music" end
        if kind == "aseprite" then
          add(key, "anim", path)
          add(key, "ase", path)
        elseif kind == "lua" and base:match("%.anim$") then
          add(key:sub(1, -6), "anim", path)
        elseif kind == "json" then
          add(key, "json", path)
        elseif kind then
          add(key, kind, path)
        end
      end
    end
  end
end

---Index the asset folder (moon.app does this at boot and on hot reload).
function M.scan(root)
  M.root = root or M.root
  M.index = {}
  scan(M.root, "")
  -- an Aseprite export is a json + image pair with a "frames" list and "meta"
  for key, e in pairs(M.index) do
    if e.json and e.image and not e.anim then
      local ok, data = pcall(moon.json.read, e.json)
      if ok and type(data) == "table" and data.frames and data.meta then e.anim = e.json end
    end
  end
  return M.index
end

---Keys of one kind (sorted), optionally under a prefix: keys("sound", "sfx").
function M.keys(kind, prefix)
  local out = {}
  for key, e in pairs(M.index) do
    if (not kind or e[kind]) and (not prefix or key:sub(1, #prefix) == prefix) then out[#out + 1] = key end
  end
  table.sort(out)
  return out
end

function M.has(key, kind)
  local e = M.index[key]
  return e ~= nil and (kind == nil or e[kind] ~= nil)
end

-- closest keys for an error message
local function suggestions(key, kind)
  local best = {}
  for k, e in pairs(M.index) do
    if not kind or e[kind] then
      local score = 0
      local n = math.min(#k, #key)
      for i = 1, n do if k:sub(i, i) == key:sub(i, i) then score = score + 1 else break end end
      if k:find(key, 1, true) or key:find(k, 1, true) then score = score + 5 end
      best[#best + 1] = { k = k, s = score }
    end
  end
  table.sort(best, function(a, b) if a.s ~= b.s then return a.s > b.s end return a.k < b.k end)
  local out = {}
  for i = 1, math.min(3, #best) do out[i] = best[i].k end
  return out
end

local function path_of(key, kind)
  local e = M.index[key]
  local p = e and e[kind]
  if p then return p end
  -- a path relative to the game folder works too
  if moon.fs.exists(key) then return key end
  local near = suggestions(key, kind)
  error(("assets: no %s '%s' under %s/%s"):format(kind, key, M.root,
    #near > 0 and (" (did you mean: " .. table.concat(near, ", ") .. "?)") or ""), 3)
end

local function cached(kind, key, make)
  local ck = kind .. ":" .. key
  local v = M.cache[ck]
  if v == nil then
    v = make()
    M.cache[ck] = v
  end
  return v
end

function M.path(key, kind) return path_of(key, kind or "image") end

function M.image(key, opts)
  local e = M.index[key]
  if e and not e.image and e.ase then return M.anim_def(key).sheet.image end
  return cached("image", key, function() return moon.gfx.image(path_of(key, "image"), opts) end)
end

-- an .aseprite file as an animation definition
local function from_aseprite(p)
  local a = moon.gfx.aseprite(p)
  local sheet = setmetatable({ image = a.image, frames = {}, fw = a.width, fh = a.height }, moon.anim.Sheet)
  for i, f in ipairs(a.frames) do sheet.frames[i] = { x = f.x, y = f.y, w = f.w, h = f.h } end
  local defs = {}
  for _, tag in ipairs(a.tags) do
    local frames, durs = {}, {}
    for i = tag.from, tag.to do
      frames[#frames + 1] = i
      durs[#durs + 1] = a.frames[i].duration
    end
    if tag.direction == "reverse" or tag.direction == "pingpong_reverse" then
      local rf, rd = {}, {}
      for i = #frames, 1, -1 do rf[#rf + 1], rd[#rd + 1] = frames[i], durs[i] end
      frames, durs = rf, rd
    end
    defs[tag.name] = { frames = frames, durations = durs, loop = (tag["repeat"] or 0) == 0, pingpong = tag.direction:match("pingpong") ~= nil }
  end
  if not next(defs) then
    local frames, durs = {}, {}
    for i, f in ipairs(a.frames) do frames[i], durs[i] = i, f.duration end
    defs.default = { frames = frames, durations = durs }
  end
  local def = { sheet = sheet, anims = moon.anim.new(sheet, defs).anims, slices = a.slices }
  for _, s in ipairs(a.slices) do
    if (s.name == "pivot" or s.name == "origin") and s.pivot then
      def.ox, def.oy = s.x + s.pivot[1], s.y + s.pivot[2]
    end
  end
  return def
end

function M.sound(key, opts)
  return cached("sound", key, function() return moon.audio.sound(path_of(key, "sound"), opts) end)
end

---Play a sound: opts = { volume, pitch, pitch_var (random +-), pan }.
function M.play(key, opts)
  local s = M.sound(key)
  if opts and opts.pitch_var then
    local o = {}
    for k, v in pairs(opts) do o[k] = v end
    o.pitch = (opts.pitch or 1) + (math.random() * 2 - 1) * opts.pitch_var
    s:play(o)
  else
    s:play(opts)
  end
  return s
end

---Path of a music track for moon.bgm.play (streamed, so it is not cached here).
function M.music(key) return path_of(key, "music") end

function M.font(key, size)
  return cached("font", key .. "@" .. tostring(size or 0), function() return moon.gfx.font(path_of(key, "font"), size) end)
end

function M.map(key) return path_of(key, "map") end

function M.json(key)
  return cached("json", key, function() return moon.json.read(path_of(key, "json")) end)
end

---Animation definition: { sheet, anims = { name = { frames, durations, loop, next, events } }, ox, oy }.
function M.anim_def(key)
  return cached("anim", key, function()
    local e = M.index[key]
    local p = e and e.anim
    if not p then
      if e and e.image then return false end
      return false
    end
    if p:match("%.aseprite$") or p:match("%.ase$") then return from_aseprite(p) end
    if p:match("%.lua$") then
      local chunk = assert(load(assert(moon.fs.read(p)), "@" .. p, "t", {}))
      local spec = chunk()
      local img = M.image(spec.image or key)
      local sheet = moon.anim.sheet(img, spec.frame[1], spec.frame[2], spec)
      local a = moon.anim.new(sheet, spec.anims)
      return { sheet = sheet, anims = a.anims, ox = spec.ox, oy = spec.oy }
    end
    local a, sheet = moon.anim.aseprite(p, M.image(key))
    return { sheet = sheet, anims = a.anims }
  end) or nil
end

---A moon.anim player for a key (for code that drives animations itself).
function M.anim(key, initial)
  local def = M.anim_def(key)
  if not def then error("assets: no animation '" .. key .. "'", 2) end
  local a = setmetatable({ sheet = def.sheet, anims = def.anims, index = 1, t = 0, speed = 1, done = false, dir = 1 }, moon.anim.Anim)
  local first = initial
  if not first then for name in pairs(def.anims) do if not first or name < first then first = name end end end
  a:play(first)
  return a
end

-- ------------------------------------------------------------------ preloading

local loaders = {
  image = M.image, sound = M.sound, font = function(k) return M.font(k) end,
  anim = function(k) return M.anim_def(k) end, json = M.json,
}

---Queue keys (or "prefix.*" patterns, or "*") to load in the background of the next frames.
function M.preload(list)
  if type(list) == "string" then list = { list } end
  for _, pat in ipairs(list) do
    local keys = {}
    if pat == "*" then
      keys = M.keys()
    elseif pat:sub(-2) == ".*" then
      keys = M.keys(nil, pat:sub(1, -2))
    else
      keys = { pat }
    end
    for _, k in ipairs(keys) do
      local e = M.index[k]
      if e then
        for kind in pairs(e) do
          if loaders[kind] and not M.cache[kind .. ":" .. k] then
            M.queue[#M.queue + 1] = { kind = kind, key = k }
            M.queued = M.queued + 1
          end
        end
      end
    end
  end
end

---Load queued files until the time budget for this frame is spent. Returns true when done.
function M.update()
  local start = moon.sys.clock()
  while #M.queue > 0 do
    local job = table.remove(M.queue, 1)
    local ok, err = pcall(loaders[job.kind], job.key)
    if not ok then moon.sys.log("warn", "assets: " .. tostring(err)) end
    M.done = M.done + 1
    if moon.sys.clock() - start > M.budget then break end
  end
  if #M.queue == 0 then M.queued, M.done = 0, 0 end
  return #M.queue == 0
end

function M.progress()
  if M.queued == 0 then return 1 end
  return M.done / M.queued
end

function M.loading() return #M.queue > 0 end

---Drop cached objects (they reload on next use).
function M.clear()
  M.cache = {}
  M.generation = M.generation + 1
end

return M
