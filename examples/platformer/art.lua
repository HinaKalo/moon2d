-- Procedural pixel art: sprites are written as strings, one character per pixel.
local art = {}

---Build an image from rows of characters and a palette {char = color}; unknown chars are transparent.
function art.image(rows, palette)
  local h, w = #rows, 0
  for _, r in ipairs(rows) do w = math.max(w, #r) end
  return moon.gfx.new_image(w, h, function(x, y)
    local ch = rows[y + 1]:sub(x + 1, x + 1)
    return palette[ch] or 0
  end)
end

---Concatenate frames (lists of rows, same size) horizontally into one sheet.
function art.sheet(frames, palette)
  local rows = {}
  for y = 1, #frames[1] do
    local parts = {}
    for _, f in ipairs(frames) do parts[#parts + 1] = f[y] end
    rows[y] = table.concat(parts)
  end
  return art.image(rows, palette)
end

art.palette = {
  k = 0x1a1c2cff, w = 0xf4f4f4ff, s = 0xffcd75ff, r = 0xb13e53ff, o = 0xef7d57ff,
  b = 0x3b5dc9ff, B = 0x29366fff, g = 0x38b764ff, G = 0x257179ff, y = 0xffcd75ff, Y = 0xa7f070ff,
}

-- hero: 12x14 frames — idle, run1, run2, jump, fall
art.hero_frames = {
  {
    "    rrrr    ",
    "   rrrrrr   ",
    "   kssssk   ",
    "   swssws   ",
    "   ssssss   ",
    "    ssss    ",
    "   bbbbbb   ",
    "  sbbbbbbs  ",
    "  sbbbbbbs  ",
    "   bbbbbb   ",
    "   BBBBBB   ",
    "   BB  BB   ",
    "   BB  BB   ",
    "  kkk  kkk  ",
  },
  {
    "    rrrr    ",
    "   rrrrrr   ",
    "   kssssk   ",
    "   swssws   ",
    "   ssssss   ",
    "    ssss    ",
    "   bbbbbb   ",
    "  sbbbbbb s ",
    " s bbbbbb   ",
    "   bbbbbb   ",
    "   BBBBBB   ",
    "  BB    BB  ",
    " BB      BB ",
    " kk      kk ",
  },
  {
    "            ",
    "    rrrr    ",
    "   rrrrrr   ",
    "   kssssk   ",
    "   swssws   ",
    "   ssssss   ",
    "    ssss    ",
    "   bbbbbbs  ",
    "  sbbbbbb   ",
    "   bbbbbb   ",
    "   BBBBBB   ",
    "    BBBB    ",
    "    BBBB    ",
    "   kk kk    ",
  },
  {
    "    rrrr    ",
    "   rrrrrr   ",
    "   kssssk   ",
    "   swssws s ",
    "   ssssss s ",
    "    ssss  s ",
    "  sbbbbbbs  ",
    "  sbbbbbb   ",
    "   bbbbbb   ",
    "   bbbbbb   ",
    "   BBBBBB   ",
    "  BB    BB  ",
    "  kk    kk  ",
    "            ",
  },
  {
    "    rrrr    ",
    "   rrrrrr   ",
    "   kssssk   ",
    "   swssws   ",
    " s ssssss s ",
    " s  ssss  s ",
    "  sbbbbbbs  ",
    "   bbbbbb   ",
    "   bbbbbb   ",
    "   bbbbbb   ",
    "   BBBBBB   ",
    "   BB  BB   ",
    "  kk    kk  ",
    "            ",
  },
}

art.slime_frames = {
  {
    "            ",
    "            ",
    "            ",
    "    gggg    ",
    "  gggggggg  ",
    " ggwkggwkgg ",
    " ggwkggwkgg ",
    "gggggggggggg",
    "GGGGGGGGGGGG",
  },
  {
    "            ",
    "            ",
    "     ggg    ",
    "   gggggg   ",
    "  ggwkgwkg  ",
    "  ggwkgwkg  ",
    "  gggggggg  ",
    " gggggggggg ",
    " GGGGGGGGGG ",
  },
}

art.coin_frames = {
  { "  yyyy  ", " yYYYYy ", "yYYyyYYy", "yYyYYyYy", "yYyYYyYy", "yYYyyYYy", " yYYYYy ", "  yyyy  " },
  { "   yy   ", "  yYYy  ", "  yYyy  ", "  yYYy  ", "  yYYy  ", "  yYyy  ", "  yYYy  ", "   yy   " },
  { "   yy   ", "   yy   ", "   yy   ", "   yy   ", "   yy   ", "   yy   ", "   yy   ", "   yy   " },
}

return art
