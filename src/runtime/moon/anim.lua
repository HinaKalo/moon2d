-- moon.anim — sprite sheet animations with per-frame durations and frame events.
--
--   local sheet = moon.anim.sheet(moon.gfx.image("hero.png"), 16, 16)       -- grid of frames
--   local a = moon.anim.new(sheet, {
--     idle = { frames = { 1, 2, 3, 4 }, fps = 6 },
--     run  = { from = 5, to = 10, fps = 12 },
--     hit  = { frames = { 11, 12 }, durations = { 0.05, 0.2 }, loop = false, next = "idle",
--              events = { [2] = "hit_frame" } },
--   })
--   a:play("run"); a:update(dt); a:draw(x, y, { flip_x = true, ox = 8, oy = 16 })
--   a.on_event = function(name, anim) ... end
--
-- Aseprite: export JSON (Array or Hash) with tags; moon.anim.aseprite("hero.json") builds sheet +
-- animations from the frame tags and per-frame durations.

local Sheet = {}
Sheet.__index = Sheet

---Slice an image into a grid of frames (1-based, row-major). Optional margin/spacing in pixels.
local function sheet(image, fw, fh, opts)
  opts = opts or {}
  local iw, ih = image:size()
  local margin, spacing = opts.margin or 0, opts.spacing or 0
  local cols = math.floor((iw - margin * 2 + spacing) / (fw + spacing))
  local rows = math.floor((ih - margin * 2 + spacing) / (fh + spacing))
  local frames = {}
  for r = 0, rows - 1 do
    for c = 0, cols - 1 do
      frames[#frames + 1] = { x = margin + c * (fw + spacing), y = margin + r * (fh + spacing), w = fw, h = fh }
    end
  end
  return setmetatable({ image = image, frames = frames, fw = fw, fh = fh }, Sheet)
end

---Draw one frame of the sheet.
function Sheet:draw(i, x, y, r, sx, sy, ox, oy)
  local f = self.frames[i]
  if not f then return end
  moon.gfx.draw_quad(self.image, f.x, f.y, f.w, f.h, x, y, r or 0, sx or 1, sy or sx or 1, (ox or 0) - (f.ox or 0), (oy or 0) - (f.oy or 0))
end

local Anim = {}
Anim.__index = Anim

local function build(def)
  local frames = def.frames
  if not frames then
    frames = {}
    for i = def.from, def.to, (def.from <= def.to) and 1 or -1 do frames[#frames + 1] = i end
  end
  local durations = {}
  for i = 1, #frames do
    durations[i] = (def.durations and def.durations[i]) or def.duration or (1 / (def.fps or 10))
  end
  return {
    frames = frames, durations = durations, loop = def.loop ~= false, next = def.next,
    events = def.events or {}, pingpong = def.pingpong,
  }
end

local function new(sheet_, defs, initial)
  local self = setmetatable({ sheet = sheet_, anims = {}, current = nil, name = nil, index = 1, t = 0, speed = 1, done = false, dir = 1 }, Anim)
  local first
  for name, def in pairs(defs) do
    self.anims[name] = build(def)
    if not first or name < first then first = name end
  end
  self:play(initial or first)
  return self
end

---Start an animation (does nothing if it is already playing unless restart is true).
function Anim:play(name, restart)
  if self.name == name and not restart and not self.done then return end
  local a = self.anims[name]
  assert(a, "anim: unknown animation '" .. tostring(name) .. "'")
  self.name, self.current, self.index, self.t, self.done, self.dir = name, a, 1, 0, false, 1
  self:_fire()
end

function Anim:_fire()
  local ev = self.current.events[self.index]
  if ev and self.on_event then self.on_event(ev, self) end
end

function Anim:update(dt)
  local a = self.current
  if not a or self.done then return end
  self.t = self.t + dt * self.speed
  while self.t >= a.durations[self.index] do
    self.t = self.t - a.durations[self.index]
    local nexti = self.index + self.dir
    if nexti > #a.frames or nexti < 1 then
      if a.pingpong then
        self.dir = -self.dir
        nexti = self.index + self.dir
        if nexti < 1 or nexti > #a.frames then nexti = self.index end
        if self.dir == 1 and not a.loop then
          self.done = true
          if a.next then self:play(a.next) end
          if self.on_done then self.on_done(self) end
          return
        end
      elseif a.loop then
        nexti = 1
      else
        self.done = true
        if self.on_done then self.on_done(self) end
        if a.next then self:play(a.next) end
        return
      end
    end
    self.index = nexti
    self:_fire()
  end
end

---Sheet frame number currently shown.
function Anim:frame() return self.current.frames[self.index] end

---Draw: opts = {r, sx, sy, ox, oy, flip_x, flip_y}.
function Anim:draw(x, y, opts)
  opts = opts or {}
  local sx, sy = opts.sx or 1, opts.sy or opts.sx or 1
  if opts.flip_x then sx = -sx end
  if opts.flip_y then sy = -sy end
  self.sheet:draw(self:frame(), x, y, opts.r or 0, sx, sy, opts.ox or 0, opts.oy or 0)
end

function Anim:clone()
  local c = setmetatable({}, Anim)
  for k, v in pairs(self) do c[k] = v end
  c.on_event, c.on_done = nil, nil
  return c
end

-- ------------------------------------------------------------------ Aseprite JSON
local function aseprite(json_path, image)
  local data = moon.json.read(json_path)
  local frames_in = data.frames
  local list = {}
  if frames_in[1] then
    list = frames_in
  else
    -- hash export: keys are "name 0.aseprite" etc.; keep numeric order
    local keys = {}
    for k in pairs(frames_in) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
      local na, nb = tonumber(a:match("(%d+)%D*$")) or 0, tonumber(b:match("(%d+)%D*$")) or 0
      if na ~= nb then return na < nb end
      return a < b
    end)
    for _, k in ipairs(keys) do list[#list + 1] = frames_in[k] end
  end
  if not image then
    local dir = json_path:match("^(.*/)") or ""
    image = moon.gfx.image(dir .. data.meta.image)
  end
  local sh = setmetatable({ image = image, frames = {} }, Sheet)
  local durations = {}
  for i, f in ipairs(list) do
    local r = f.frame
    local sss = f.spriteSourceSize or { x = 0, y = 0 }
    sh.frames[i] = { x = r.x, y = r.y, w = r.w, h = r.h, ox = sss.x, oy = sss.y }
    durations[i] = (f.duration or 100) / 1000
  end
  sh.fw = list[1] and (list[1].sourceSize or list[1].frame).w or 0
  sh.fh = list[1] and (list[1].sourceSize or list[1].frame).h or 0
  local defs = {}
  local tags = data.meta.frameTags or {}
  for _, tag in ipairs(tags) do
    local frames, durs = {}, {}
    for i = tag.from + 1, tag.to + 1 do
      frames[#frames + 1] = i
      durs[#durs + 1] = durations[i]
    end
    if tag.direction == "reverse" then
      local rf, rd = {}, {}
      for i = #frames, 1, -1 do rf[#rf + 1] = frames[i]; rd[#rd + 1] = durs[i] end
      frames, durs = rf, rd
    end
    local loop = true
    if tag["repeat"] and tonumber(tag["repeat"]) and tonumber(tag["repeat"]) > 0 then loop = false end
    defs[tag.name] = { frames = frames, durations = durs, loop = loop, pingpong = tag.direction == "pingpong" }
  end
  if not next(defs) then
    local frames = {}
    for i = 1, #list do frames[i] = i end
    defs.default = { frames = frames, durations = durations }
  end
  return new(sh, defs), sh
end

return { sheet = sheet, new = new, aseprite = aseprite, Anim = Anim, Sheet = Sheet }
