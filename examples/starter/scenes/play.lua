return {
  title = "Garden",
  world = { gravity = 600 },
  level = "garden",
  camera = { follow = "player", smooth = 8 },
  load = function(self)
    self.world.bottom = self.level.height + 64
    moon.hud.banner("Slime Garden", "collect the coins")
  end,
  update = function(self, dt)
    local p = self.world:find("player")
    if p and p.invuln then p.invuln = math.max(0, p.invuln - dt) end
    if self.world:count("pickup") == 0 and not self.done then
      self.done = true
      moon.app.go("victory", { lines = { "All " .. moon.app.state.coins .. " coins!" } })
    end
  end,
  hud = function(self)
    local p = self.world:find("player")
    if p then moon.hud.bar(6, 6, 50, 5, p.health.hp, p.health.max, { color = 0xe04040ff }) end
    moon.hud.text("Coins " .. moon.app.state.coins, "top-right")
  end,
}
