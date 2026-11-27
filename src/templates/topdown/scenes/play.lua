-- The arena: waves from data/waves.lua, effects, HUD; victory after the last wave.
local kit = moon.kit

-- particle emitters used by the prefabs: moon.effects.burst(name, count, x, y)
moon.effects.emitter("spark", { speed = { 30, 70 }, life = { 0.1, 0.25 }, size = { 1, 2 }, spread = math.pi * 2, colors = { 0xffcd75ff, 0xffffffff } })
moon.effects.emitter("pop", { speed = { 20, 90 }, life = { 0.2, 0.5 }, size = { 1, 3 }, spread = math.pi * 2, colors = { 0xb13e53ff, 0xef7d57ff } })
moon.effects.emitter("dash", { speed = { 10, 40 }, life = { 0.15, 0.3 }, size = { 1, 2 }, spread = math.pi * 2, colors = { 0x73eff7ff, 0x41a6f6ff } })

return {
  world = true,
  level = "arena",
  camera = { follow = "player", smooth = 8 },
  background = 0x1a1c2cff,

  load = function(self)
    moon.app.state.score = 0
    self.waves = kit.waves.new("arena")
    local w, h = 30 * 16, 13 * 16
    self.points = { n = { w / 2, 24 }, s = { w / 2, h - 20 }, e = { w - 24, h / 2 }, w = { 24, h / 2 } }
  end,

  update = function(self, dt)
    for _, ev in ipairs(kit.waves.update(self.waves, dt, self.world, { points = self.points })) do
      if ev[1] == "wave" then moon.hud.banner(ev[3] or ("Wave " .. ev[2])) end
      if ev[1] == "done" then
        local best = moon.prefs.best("best_score", moon.app.state.score)
        moon.app.go("victory", { lines = { "Score " .. moon.app.state.score, best and "New best!" or "" } })
      end
    end
  end,

  draw = function(self)
    -- floor grid
    local g = moon.gfx
    g.set_color(0x262b44ff)
    for x = 16, 29 * 16, 32 do g.line(x, 16, x, 12 * 16) end
    for y = 16, 12 * 16, 32 do g.line(16, y, 29 * 16, y) end
    g.set_color("white")
  end,

  hud = function(self)
    local p = self.world:find("player")
    if p then
      for i = 1, p.health.max do
        moon.gfx.set_color(i <= p.health.hp and 0xb13e53ff or 0x333c57ff)
        moon.gfx.rect("fill", 6 + (i - 1) * 9, 6, 7, 7)
      end
      moon.gfx.set_color("white")
    end
    moon.hud.text("Score " .. moon.app.state.score, "top-right")
    moon.hud.text(("Wave %d/%d"):format(math.max(1, kit.waves.current(self.waves)), kit.waves.total(self.waves)), "top")
  end,
}
