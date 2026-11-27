-- The backlog: what was said so far, newest at the bottom. Up/down or the wheel scrolls; Esc closes.
return {
  modal = true,
  load = function(self, args)
    self.lines = args.lines or {}
    self.top = math.max(1, #self.lines - 9)
  end,
  update = function(self)
    local _, wy = moon.input.wheel()
    if moon.input.pressed("up") or wy > 0 then self.top = math.max(1, self.top - 1) end
    if moon.input.pressed("down") or wy < 0 then self.top = math.min(math.max(1, #self.lines - 9), self.top + 1) end
    if moon.input.pressed("cancel") or moon.input.pressed("log") then
      moon.input.consume("log")
      moon.app.back()
    end
  end,
  ui = function(self)
    local g = moon.gfx
    g.set_color(0x101020e8)
    g.rect("fill", 8, 8, 304, 164)
    g.set_color(0xffd080ff)
    g.print("Backlog", 16, 12)
    g.set_color(0xf4f4f4ff)
    for i = 0, 9 do
      local line = self.lines[self.top + i]
      if line then g.print(line, 16, 28 + i * 14, { width = 288 }) end
    end
    g.set_color("white")
  end,
}
