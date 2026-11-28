-- Procedural art for Wildwood: terrain tilesets (base variants + transition edges and corners) and
-- pixel sprites written as strings. Everything is generated once, on first use.
local art = {}

local function hash(x, y, s)
  local h = (x * 374761393 + y * 668265263 + s * 1442695041) & 0xffffffff
  h = ((h ~ (h >> 13)) * 1274126177) & 0xffffffff
  return h ~ (h >> 16)
end

local function shade(c, k)
  local r, g, b = (c >> 24) & 255, (c >> 16) & 255, (c >> 8) & 255
  r, g, b = math.min(255, math.floor(r * k)), math.min(255, math.floor(g * k)), math.min(255, math.floor(b * k))
  return (r << 24) | (g << 16) | (b << 8) | 255
end

local T = 16 -- source tile size

---A terrain tileset: row 0 = 4 base variants, then a 4x4 grid of edges (by mask N=1 E=2 S=4 W=8)
---and a 4x4 grid of corners (NE=1 SE=2 SW=4 NW=8). Colors: base, dark speckle, light speckle.
function art.tileset(seed, base, dark, light, opts)
  opts = opts or {}
  local depth = opts.depth or 4
  local function texel(x, y, lx, ly)
    local h = hash(x, y, seed) % 100
    if opts.waves and (ly + (lx // 4)) % 6 == 0 and h < 45 then return light end
    if h < (opts.dark or 10) then return dark end
    if h > 100 - (opts.light or 6) then return light end
    return base
  end
  return moon.gfx.new_image(T * 4, T * 9, function(x, y)
    local lx, ly = x % T, y % T
    if y < T then return texel(x, y, lx, ly) end
    local gy = (y - T) // T
    if gy < 4 then
      local mask = gy * 4 + x // T
      local d = depth + hash(x, y, seed + 7) % 2
      local on = ((mask & 1) ~= 0 and ly < d) or ((mask & 2) ~= 0 and lx > T - 1 - d)
        or ((mask & 4) ~= 0 and ly > T - 1 - d) or ((mask & 8) ~= 0 and lx < d)
      return on and texel(x, y, lx, ly) or 0
    end
    local dmask = (gy - 4) * 4 + x // T
    local r = depth + 1 + hash(x, y, seed + 9) % 2
    local function near(cx, cy) return (lx - cx) ^ 2 + (ly - cy) ^ 2 < r * r end
    local on = ((dmask & 1) ~= 0 and near(T - 1, 0)) or ((dmask & 2) ~= 0 and near(T - 1, T - 1))
      or ((dmask & 4) ~= 0 and near(0, T - 1)) or ((dmask & 8) ~= 0 and near(0, 0))
    return on and texel(x, y, lx, ly) or 0
  end)
end

art.base = { { x = 0, y = 0 }, { x = 16, y = 0 }, { x = 32, y = 0 }, { x = 48, y = 0 } }
art.edges = { x = 0, y = 16 }
art.corners = { x = 0, y = 80 }

local cache = {}
local function once(key, make)
  local v = cache[key]
  if not v then
    v = make()
    cache[key] = v
  end
  return v
end

art.palette = {
  k = 0x1a1c2cff, w = 0xf4f4f4ff, s = 0x94b0c2ff, S = 0x566c86ff, g = 0x38b764ff, G = 0x257179ff,
  Y = 0xa7f070ff, t = 0x8a5a3cff, T = 0x5d3a28ff, r = 0xb13e53ff, R = 0xef7d57ff, y = 0xffcd75ff,
  b = 0x3b5dc9ff, B = 0x29366fff, p = 0xffcd75ff, o = 0xef7d57ff, n = 0x6b4a2bff,
}

---An image from rows of characters (unknown characters are transparent).
function art.image(rows, palette)
  palette = palette or art.palette
  local h, w = #rows, 0
  for _, r in ipairs(rows) do w = math.max(w, #r) end
  return moon.gfx.new_image(w, h, function(x, y)
    return palette[rows[y + 1]:sub(x + 1, x + 1)] or 0
  end)
end

---Frames (lists of rows) side by side; every frame is padded to the widest row.
function art.sheet(frames, palette)
  local fw, fh = 0, 0
  for _, f in ipairs(frames) do
    fh = math.max(fh, #f)
    for _, r in ipairs(f) do fw = math.max(fw, #r) end
  end
  local rows = {}
  for y = 1, fh do
    local parts = {}
    for _, f in ipairs(frames) do
      local r = f[y] or ""
      parts[#parts + 1] = r .. string.rep(" ", fw - #r)
    end
    rows[y] = table.concat(parts)
  end
  return art.image(rows, palette), fw, fh
end

-- ------------------------------------------------------------------ terrain
function art.water() return once("water", function() return art.tileset(1, 0x3b5dc9ff, 0x29366fff, 0x73eff7ff, { waves = true, dark = 4, light = 0 }) end) end
function art.sand() return once("sand", function() return art.tileset(2, 0xe8c170ff, 0xc4a05aff, 0xf7e3a4ff) end) end
function art.grass() return once("grass", function() return art.tileset(3, 0x38b764ff, 0x2f9e5aff, 0x5cc977ff, { dark = 12, light = 6 }) end) end
function art.forest() return once("forest", function() return art.tileset(4, 0x24734dff, 0x1a4a3aff, 0x38b764ff, { dark = 18, light = 6 }) end) end
function art.road() return once("road", function() return art.tileset(5, 0x9d7a52ff, 0x6b4a2bff, 0xc8a77aff, { depth = 3 }) end) end
function art.rocky() return once("rocky", function() return art.tileset(6, 0x7b8aa0ff, 0x566c86ff, 0xb3c2d6ff, { dark = 20 }) end) end

-- ------------------------------------------------------------------ props
local tree_frames = {
  {
    "     GGGG     ",
    "   GGggggGG   ",
    "  GggYggggGG  ",
    " GgYYgggggggG ",
    " GggggggggggG ",
    "GggggYgggggGG ",
    "GgggYYggggggG ",
    "GGgggggggggGG ",
    " GgggggggYggG ",
    " GGggggggggGG ",
    "  GGgggggGGG  ",
    "   GGGgGGGG   ",
    "     GtTG     ",
    "      tT      ",
    "      tT      ",
    "      tT      ",
    "     ttTT     ",
    "    tt  TT    ",
  },
  {
    "      G       ",
    "     GgG      ",
    "    GgYgG     ",
    "     GgG      ",
    "    GgggG     ",
    "   GgYgggG    ",
    "    GgggG     ",
    "   GggggGG    ",
    "  GgYggggGG   ",
    "   GggggggG   ",
    "  GgggggYggG  ",
    " GGgggggggggG ",
    "  GGGGgGGGG   ",
    "      tT      ",
    "      tT      ",
    "      tT      ",
    "     ttTT     ",
    "              ",
  },
}

function art.tree() return once("tree", function() return (art.sheet(tree_frames)) end) end
art.tree_size = { 14, 18 }

function art.stump()
  return once("stump", function()
    return art.image({ "  tttt  ", " tnnnnT ", " tttTTT ", "tt tT TT" })
  end)
end

function art.sapling()
  return once("sapling", function()
    return art.image({ "   g    ", "  gYg g ", " g gYgg ", "  ggg   ", "   t    ", "   t    " })
  end)
end

local tuft_frames = {
  { " g  g  g ", " gY g Yg ", "  gYgYg  ", " gggYggg " },
  { "  g   g  ", " Yg g gY ", " gYgggYg ", "  ggggg  " },
  { "g   g  g ", "gY gY gY ", " gggYggg ", "  ggggg  " },
}
function art.tuft() return once("tuft", function() return (art.sheet(tuft_frames)) end) end
art.tuft_size = { 9, 4 }
function art.tuft_cut() return once("tuft_cut", function() return art.image({ " t t  t ", " tgtgtg " }) end) end

function art.bush()
  return once("bush", function()
    return art.image({ "   GGGG   ", "  GgrggG  ", " GggggrgG ", " GrgggggG ", "GgggrgggrG", " GggggggG ", "  GGGGGG  " })
  end)
end
function art.bush_empty()
  return once("bush_empty", function()
    return art.image({ "   GGGG   ", "  GgggggG ", " GggggggG ", " GgggggggG", "GggggggggG", " GggggggG ", "  GGGGGG  " })
  end)
end

local rock_frames = {
  { "   SSSS   ", "  SssssS  ", " SsswsssS ", "SsssssssSS", "SSSSSSSSS " },
  { "    SSS   ", "  SSsssS  ", " SsssssSS ", "SsswssssS ", " SSSSSSSS " },
}
function art.rock() return once("rock", function() return (art.sheet(rock_frames)) end) end
art.rock_size = { 10, 5 }

-- ------------------------------------------------------------------ creatures and items
local hero_frames = {
  { "   nnnn   ", "  nnnnnn  ", "  nppppn  ", "  pkppkp  ", "  pppppp  ", "   pppp   ", "  oooooo  ", " poooooop ", " poooooop ", "  oooooo  ", "  BBBBBB  ", "  BB  BB  ", "  BB  BB  ", "  kk  kk  " },
  { "   nnnn   ", "  nnnnnn  ", "  nppppn  ", "  pkppkp  ", "  pppppp  ", "   pppp   ", "  oooooo  ", " poooooop ", "  oooooo p", "  oooooo  ", "  BBBBBB  ", " BB    BB ", " BB    BB ", " kk    kk " },
}
function art.hero() return once("hero", function() return (art.sheet(hero_frames)) end) end
art.hero_size = { 10, 14 }

local rabbit_frames = {
  { " w  w  ", " w  w  ", " wwww  ", "wkwwww ", " wwwwww", "  w  w " },
  { " w  w  ", " w  w  ", " wwww  ", "wkwwww ", "wwwwww ", " w   w " },
}
function art.rabbit() return once("rabbit", function() return (art.sheet(rabbit_frames)) end) end
art.rabbit_size = { 7, 6 }

local icons = {
  log = { "  tttt  ", " tnnnnT ", "ttttTTTT", " tttTTT " },
  grass = { " g g g ", " gYgYg ", "  ggg  ", "  ttt  " },
  berries = { "  g    ", " rr rr ", "rRrrRrr", " rr rr " },
  rock = { "  SSS  ", " SsswS ", "SssssSS", " SSSSS " },
  sapling = { "  g g ", " gYgg ", "  gg  ", "  t   " },
  meat = { " rRr  ", "rRRRr ", "rRRrrw", " rr  w" },
}
function art.icon(name)
  return once("icon:" .. name, function() return art.image(icons[name] or icons.rock) end)
end

return art
