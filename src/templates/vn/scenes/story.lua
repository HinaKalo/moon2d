-- The stage: draws backgrounds and characters from the story's fields, runs the text box, keeps a
-- backlog, and saves the story's position with the scene (the pause menu's save slots).
local g = moon.gfx
local W, H = 320, 180

local BACKGROUNDS = {
  platform = function(t)
    g.set_color(0x1a1c2cff) g.rect("fill", 0, 0, W, H)
    g.set_color(0x333c57ff) g.rect("fill", 0, 110, W, 70)
    g.set_color(0x566c86ff) g.rect("fill", 0, 108, W, 3)
    g.set_color(0x29366fff)
    for x = 10, W, 70 do g.rect("fill", x, 40, 4, 70) end
    -- the broken lamp flickers
    local on = math.sin(t * 13) + math.sin(t * 7.3) > -0.6
    g.set_color(on and 0xffcd75ff or 0x5d275dff) g.circle("fill", 254, 44, 4)
    if on then g.set_color(0xffcd7520) g.circle("fill", 254, 60, 40) end
  end,
  train = function(t)
    g.set_color(0x29366fff) g.rect("fill", 0, 0, W, H)
    g.set_color(0x1a1c2cff)
    for i = 0, 3 do g.rect("fill", 20 + i * 78, 30, 60, 40) end
    g.set_color(0x566c86ff)
    for i = 0, 3 do
      local x = (20 + i * 78 - t * 90) % (W + 60) - 30
      g.rect("fill", x, 52, 8, 2)                -- lights passing outside
    end
    g.set_color(0x3b5dc9ff) g.rect("fill", 0, 120, W, 60)
  end,
  dawn = function(t)
    for y = 0, 110, 10 do
      g.set_color(y < 50 and 0xef7d57ff or 0xffcd75ff)
      g.rect("fill", 0, y, W, 10)
    end
    g.set_color(0x41a6f6ff) g.rect("fill", 0, 110, W, 70)
    g.set_color(0xf4f4f4ff) g.circle("fill", 160, 110 - math.min(t * 3, 20), 14)
  end,
}

local function draw_mira(x, alpha)
  local a = math.floor(alpha * 255)
  local function c(rgb) return (rgb & 0xffffff00) | a end
  g.set_color(c(0x3b5dc9ff)) g.ellipse("fill", x, 172, 34, 52)        -- coat
  g.set_color(c(0xffcd75ff)) g.circle("fill", x, 100, 20)             -- face
  g.set_color(c(0x5d275dff)) g.arc("fill", x, 96, 22, math.pi, math.pi * 2)
  g.rect("fill", x - 22, 96, 6, 26)                                    -- hair
  g.rect("fill", x + 16, 96, 6, 26)
  g.set_color(c(0x1a1c2cff)) g.circle("fill", x - 7, 102, 2) g.circle("fill", x + 7, 102, 2)
  g.set_color(c(0xef7d57ff)) g.rect("fill", x - 18, 126, 36, 6)       -- scarf
end

return {
  world = true,              -- an (empty) world makes this a gameplay scene: save slots work
  background = 0x000000ff,
  state = { log = {} },

  load = function(self)
    self.t, self.bg, self.show, self.alpha = 0, "platform", nil, 0
    local graph = moon.app.data.story
    self.runner = moon.dialogue.new(graph, {
      vars = { trust = 0 },
      fields = {
        bg = function(v) self.bg, self.t = v, 0 end,
        show = function(v) self.show = v or nil end,
        ending = function(v) self.ending = v end,
      },
      on_line = function(line, r)
        self.state.vn = r:save()
        local log = self.state.log
        local text = (line.speaker and (line.speaker .. ": ") or "") .. line.text
        if log[#log] ~= text then log[#log + 1] = text end
        while #log > 40 do table.remove(log, 1) end
      end,
      on_end = function()
        moon.app.go("credits", { lines = { "Ending:", self.ending or "?", "", "Thanks for reading." } })
      end,
    })
    self.box = moon.dialogue.box(self.runner, { h = 52, cps = 45 })
    -- back from a save slot: the same line, with the same variables
    if self.state.vn then self.runner:load(self.state.vn) else self.runner:start("start") end
  end,

  update = function(self, dt)
    self.t = self.t + dt
    local target = self.show and 1 or 0
    self.alpha = self.alpha + (target - self.alpha) * math.min(1, dt * 8)
    if moon.input.pressed("log") then
      moon.input.consume("log")
      moon.app.push("backlog", { lines = self.state.log })
      return
    end
    -- hold skip: finish lines instantly and advance (never through choices)
    local line = self.runner:line()
    if moon.input.down("skip") and line and not line.choices then
      self.skip_t = (self.skip_t or 0) + dt
      if self.skip_t > 0.08 then
        self.skip_t = 0
        self.runner:advance()
      end
    end
    self.box:update(dt)
  end,

  draw = function(self)
    BACKGROUNDS[self.bg](self.t)
    if self.show and self.alpha > 0.01 then
      draw_mira(self.show[2] == "left" and 90 or 230, self.alpha)
    end
    g.set_color("white")
  end,

  ui = function(self)
    self.box:draw()
    moon.hud.text("L: log  Ctrl: skip  Esc: menu", "top-right", { size = 10, color = 0x94b0c2ff })
  end,
}
