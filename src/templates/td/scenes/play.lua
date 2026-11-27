-- The battlefield: a road through a 20x10 grid. Click grass to build the selected tower (1-3),
-- click a tower to upgrade it, X sells the tower under the cursor, Space starts the next wave.
local td = moon.kit.td
local g = moon.gfx
local CELL, COLS, ROWS = 16, 20, 10

-- the road as grid cells; creeps walk from the first to the last
local ROAD = { { -1, 2 }, { 4, 2 }, { 4, 7 }, { 9, 7 }, { 9, 1 }, { 15, 1 }, { 15, 6 }, { 20, 6 } }

local function center(c, r) return c * CELL + CELL / 2, r * CELL + CELL / 2 end

local function road_cells()
  local set = {}
  for i = 1, #ROAD - 1 do
    local a, b = ROAD[i], ROAD[i + 1]
    local dc, dr = b[1] > a[1] and 1 or (b[1] < a[1] and -1 or 0), b[2] > a[2] and 1 or (b[2] < a[2] and -1 or 0)
    local c, r = a[1], a[2]
    while true do
      set[c .. "," .. r] = true
      if c == b[1] and r == b[2] then break end
      c, r = c + dc, r + dr
    end
  end
  return set
end

return {
  background = 0x38b764ff,
  pausable = true,               -- Esc opens the pause menu (scenes without a world default to false)
  camera = false,

  load = function(self)
    local path = {}
    for i, p in ipairs(ROAD) do path[i] = { center(p[1], p[2]) } end
    self.td = td.new({ paths = { path }, lives = 20 })
    self.road = road_cells()
    self.gold = 100
    self.wave = 0
    self.queue = {}          -- creeps waiting to enter: { at = seconds, spec }
    self.clock = 0
    self.selected = 1
    self.shots = {}          -- short-lived lines for the "shot" events
    self.cells = {}          -- "c,r" -> tower index
  end,

  start_wave = function(self)
    local waves = moon.app.data.waves
    if self.wave >= #waves or #self.queue > 0 then return end
    self.wave = self.wave + 1
    for _, group in ipairs(waves[self.wave]) do
      for i = 1, group.n do
        self.queue[#self.queue + 1] = { at = self.clock + (i - 1) * group.every, spec = group }
      end
    end
    table.sort(self.queue, function(a, b) return a.at < b.at end)
    moon.hud.banner("Wave " .. self.wave)
  end,

  update = function(self, dt)
    self.clock = self.clock + dt
    for i = 1, 3 do
      if moon.input.pressed("tower" .. i) then self.selected = i end
    end
    if moon.input.pressed("next_wave") then self:start_wave() end

    -- spawn what is due
    while self.queue[1] and self.queue[1].at <= self.clock do
      td.spawn(self.td, table.remove(self.queue, 1).spec)
    end

    for _, ev in ipairs(td.update(self.td, dt)) do
      if ev[1] == "shot" then
        self.shots[#self.shots + 1] = { x1 = ev[2].x, y1 = ev[2].y, x2 = ev[3].x, y2 = ev[3].y, t = 0.08, color = ev[2].color }
      elseif ev[1] == "kill" then
        self.gold = self.gold + ev[3]
        moon.feel.popup("+" .. ev[3], ev[2].x, ev[2].y - 6, { color = 0xffcd75ff })
      elseif ev[1] == "leak" then
        moon.feel.kick(0, 2)
      end
    end
    for i = #self.shots, 1, -1 do
      local s = self.shots[i]
      s.t = s.t - dt
      if s.t <= 0 then table.remove(self.shots, i) end
    end

    -- mouse: build, upgrade, sell
    local mx, my = moon.input.mouse()
    local c, r = math.floor(mx / CELL), math.floor(my / CELL)
    self.hover = (c >= 0 and c < COLS and r >= 0 and r < ROWS) and { c, r } or nil
    if self.hover then
      local key = c .. "," .. r
      local index = self.cells[key]
      if moon.input.mouse_pressed("left") then
        if index then
          local t = self.td.towers[index]
          local def = moon.app.data.towers[t.type]
          if self.gold >= def.upgrade_cost * t.level then
            self.gold = self.gold - def.upgrade_cost * t.level
            td.upgrade(self.td, index, def.upgrade)
          end
        elseif not self.road[key] then
          local def = moon.app.data.towers[self.selected]
          if self.gold >= def.cost then
            self.gold = self.gold - def.cost
            local x, y = center(c, r)
            local t = td.build(self.td, { x = x, y = y, range = def.range, rate = def.rate, damage = def.damage,
              target = def.target, splash = def.splash, slow = def.slow, kind = def.kind })
            t.type, t.color, t.spent = self.selected, def.color, def.cost
            self.cells[key] = #self.td.towers
          end
        end
      elseif moon.input.pressed("sell") and index then
        local t = self.td.towers[index]
        self.gold = self.gold + math.floor(moon.app.data.towers[t.type].cost * 0.6)
        table.remove(self.td.towers, index)
        -- indices after it moved down by one
        self.cells[key] = nil
        for k, v in pairs(self.cells) do if v > index then self.cells[k] = v - 1 end end
      end
    end

    -- the end (once: the scene keeps updating during the fade out)
    if self.ended then return end
    if self.td.lives <= 0 then
      self.ended = true
      moon.app.go("gameover", { lines = { "Reached wave " .. self.wave } })
    elseif self.wave == #moon.app.data.waves and #self.queue == 0 and #self.td.creeps == 0 then
      self.ended = true
      moon.app.go("victory", { lines = { "Lives left " .. self.td.lives, "Gold " .. self.gold } })
    end
  end,

  draw = function(self)
    -- road
    g.set_color(0xd4a373ff)
    for key in pairs(self.road) do
      local c, r = key:match("(-?%d+),(-?%d+)")
      g.rect("fill", tonumber(c) * CELL, tonumber(r) * CELL, CELL, CELL)
    end
    -- hover
    if self.hover then
      local c, r = self.hover[1], self.hover[2]
      local key = c .. "," .. r
      local ok = not self.road[key]
      g.set_color(ok and 0xffffff40 or 0xff000040)
      g.rect("fill", c * CELL, r * CELL, CELL, CELL)
      local def = moon.app.data.towers[self.selected]
      if ok and not self.cells[key] then
        local x, y = center(c, r)
        g.set_color(0xffffff60)
        g.circle("line", x, y, def.range)
      end
    end
    -- towers
    for _, t in ipairs(self.td.towers) do
      g.set_color(0x1a1c2cff)
      g.rect("fill", t.x - 6, t.y - 6, 12, 12)
      g.set_color(t.color)
      g.rect("fill", t.x - 5, t.y - 5, 10, 10)
      for l = 1, t.level - 1 do g.rect("fill", t.x - 6 + (l - 1) * 4, t.y + 7, 3, 2) end
    end
    -- creeps
    for _, c in ipairs(self.td.creeps) do
      local big = c.kind == "brute"
      g.set_color(c.slow > 0 and 0x73eff7ff or (big and 0x5d275dff or 0xb13e53ff))
      g.circle("fill", c.x, c.y, big and 6 or 4)
      moon.hud.bar(c.x - 5, c.y - (big and 10 or 8), 10, 2, c.hp, c.max_hp, { color = 0xe04040ff })
    end
    for _, s in ipairs(self.shots) do
      g.set_color(s.color or 0xffffffff)
      g.line(s.x1, s.y1, s.x2, s.y2)
    end
    g.set_color("white")
  end,

  hud = function(self)
    local y = ROWS * CELL
    g.set_color(0x1a1c2cff)
    g.rect("fill", 0, y, 320, 20)
    for i, def in ipairs(moon.app.data.towers) do
      local x = 4 + (i - 1) * 78
      g.set_color(i == self.selected and 0xffffffff or 0x566c86ff)
      g.rect("line", x, y + 3, 74, 14)
      g.set_color(def.color)
      g.rect("fill", x + 3, y + 5, 10, 10)
      g.set_color(0x1a1c2cff)
      g.print(tostring(i), x + 5, y + 6)            -- the hotkey
      g.set_color(self.gold >= def.cost and 0xf4f4f4ff or 0x94b0c2ff)
      g.print(("%s %d"):format(def.name, def.cost), x + 16, y + 6)
    end
    g.set_color("white")
    moon.hud.text(("Gold %d  Lives %d"):format(self.gold, self.td.lives), "top-left", { margin = 4 })
    local waves = #moon.app.data.waves
    local hint = #self.queue > 0 and ("Wave %d/%d"):format(self.wave, waves) or (self.wave < waves and "Space: next wave" or "Last wave")
    moon.hud.text(hint, "top-right", { margin = 4 })
  end,
}
