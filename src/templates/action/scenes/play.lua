-- The street fight: gravity world, hit resolution after the fighters move, combo counter, waves.
local kit = moon.kit
local combat = require("combat")
local g = moon.gfx

moon.effects.emitter("hit", { speed = { 30, 80 }, life = { 0.08, 0.2 }, size = { 1, 2 }, spread = math.pi * 2, colors = { 0xffffffff, 0xffcd75ff } })
moon.effects.emitter("impact", { speed = { 40, 140 }, life = { 0.15, 0.4 }, size = { 1, 3 }, spread = math.pi * 2, damping = 3, colors = { 0xffcd75ff, 0xef7d57ff, 0xffffffff } })

return {
  world = { gravity = 700 },
  level = "street",
  camera = { follow = "player", smooth = 6 },
  background = 0x262b44ff,

  load = function(self)
    moon.app.state.score = 0
    self.waves = kit.waves.new("street")
    self.points = { left = { 24, 150 }, right = { 27 * 16 - 8, 150 } }
    self.combo, self.combo_t = 0, 0
  end,

  ---Called by the hero when a hit lands.
  on_combo = function(self, h)
    self.combo = self.combo + 1
    self.combo_t = 1.2
    moon.app.state.score = moon.app.state.score + 10 * self.combo
  end,

  update = function(self, dt)
    self.combo_t = math.max(0, self.combo_t - dt)
    if self.combo_t <= 0 then self.combo = 0 end
    for _, ev in ipairs(kit.waves.update(self.waves, dt, self.world, { points = self.points })) do
      if ev[1] == "wave" and ev[3] then moon.hud.banner(ev[3]) end
      if ev[1] == "done" then
        local best = moon.prefs.best("best_score", moon.app.state.score)
        moon.app.go("victory", { lines = { "Score " .. moon.app.state.score, best and "New best!" or "" } })
      end
    end
  end,

  late_update = function(self) combat.resolve(self.world) end,

  draw_back = function(self)
    -- the city behind the street
    for i = 0, 12 do
      local x = i * 36
      local h = 40 + (i * 37) % 50
      g.set_color(0x1a1c2cff)
      g.rect("fill", x, 160 - h, 30, h)
      g.set_color(0xffcd7540)
      for wy = 160 - h + 6, 150, 12 do g.rect("fill", x + 6, wy, 4, 4) g.rect("fill", x + 18, wy, 4, 4) end
    end
    g.set_color("white")
  end,

  draw = function(self)
    local dbg = package.loaded["moon.debug"]
    if dbg and dbg.show_shapes then combat.draw_boxes(self.world) end   -- F3
  end,

  hud = function(self)
    local p = self.world:find("player")
    if p then moon.hud.bar(6, 6, 80, 6, p.health.hp, p.health.max, { color = 0xe04040ff }) end
    moon.hud.text("Score " .. moon.app.state.score, "top-right")
    if self.combo >= 2 then moon.hud.text(self.combo .. " hits!", "right", { color = 0xffcd75ff, dy = -30 }) end
    moon.hud.text("J attack  K heavy  L dodge  Space jump", "bottom", { color = 0x94b0c2ff })
  end,
}
