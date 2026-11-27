-- The bag: inventory grid, equipment and stats. Click or Enter equips / drinks; I or Esc closes.
local kit = moon.kit

return {
  modal = true,

  load = function(self)
    self.sel = 1
    self.args.player = self.args.player or moon.app.world():find("player")
  end,

  update = function(self, dt)
    local p = self.args.player
    if moon.input.pressed("bag") or moon.input.pressed("cancel") then
      moon.input.consume("bag")
      moon.input.consume("cancel")
      return moon.app.back()
    end
    local cols = 5
    if moon.input.pressed("right") then self.sel = math.min(p.inventory.size, self.sel + 1) end
    if moon.input.pressed("left") then self.sel = math.max(1, self.sel - 1) end
    if moon.input.pressed("down") then self.sel = math.min(p.inventory.size, self.sel + cols) end
    if moon.input.pressed("up") then self.sel = math.max(1, self.sel - cols) end
    if moon.input.pressed("confirm") or moon.input.pressed("interact") or self.clicked then
      self.clicked = false
      local s = kit.inventory.get(p.inventory, self.sel)
      local d = s and moon.data.find("items", s.id)
      if d and d.slot then
        kit.equipment.equip_from(p.equipment, p.inventory, self.sel, p.stats)
      elseif d and d.heal then
        kit.inventory.remove(p.inventory, s.id, 1)
        kit.stats.change(p.stats, "hp", d.heal)
      end
    end
  end,

  ui = function(self)
    local g = moon.gfx
    local p = self.args.player
    local sw, sh = g.dimensions()
    g.set_color(0x0b0d18d0)
    g.rect("fill", 0, 0, sw, sh)
    g.set_color(0xffcd75ff)
    g.print("Bag", 16, 12, { outline = 0x0b0d18ff })
    local hover = moon.hud.inventory(p.inventory, 16, 26, { cols = 5, cell = 20, selected = self.sel })
    if hover then
      self.sel = hover
      if moon.input.mouse_pressed("left") then self.clicked = true end
    end
    -- equipment and stats
    local x = 140
    g.set_color(0xffcd75ff)
    g.print("Equipped", x, 12)
    local y = 26
    for _, slot in ipairs(p.equipment.slots) do
      local id = kit.equipment.get(p.equipment, slot)
      local d = id and moon.data.find("items", id)
      g.set_color(0xf4f4f4ff)
      g.print(("%-7s %s"):format(slot, d and d.name or "-"), x, y)
      y = y + 12
    end
    y = y + 6
    local hp, max = kit.stats.pool(p.stats, "hp")
    for _, line in ipairs({
      ("HP %d / %d"):format(hp, max),
      ("Attack %d   Defense %d"):format(kit.stats.get(p.stats, "atk"), kit.stats.get(p.stats, "def")),
      ("Speed %d"):format(kit.stats.get(p.stats, "speed")),
    }) do
      g.print(line, x, y)
      y = y + 12
    end
    local s = kit.inventory.get(p.inventory, self.sel)
    local d = s and moon.data.find("items", s.id)
    if d then
      local cx = 16 + ((self.sel - 1) % 5) * 22
      local cy = 26 + math.floor((self.sel - 1) / 5) * 22
      moon.hud.tooltip(d.name .. "\n" .. (d.desc or ""), cx + 10, cy + 10)
    end
    g.set_color(0x94b0c2ff)
    g.print("Enter: use / equip    I: close", 16, sh - 16)
    g.set_color("white")
  end,
}
