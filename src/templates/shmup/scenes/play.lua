-- The stage: a parallax starfield, waves from data/waves.lua, the HUD; victory after the last wave.
local kit = moon.kit
local W, H = 320, 180

moon.effects.emitter("spark", { speed = { 20, 60 }, life = { 0.05, 0.15 }, size = { 1, 2 }, spread = math.pi * 2, colors = { 0xa7f070ff, 0xffffffff } })
moon.effects.emitter("boom", { speed = { 20, 120 }, life = { 0.2, 0.6 }, size = { 1, 3 }, spread = math.pi * 2, damping = 2, colors = { 0xffcd75ff, 0xef7d57ff, 0xb13e53ff } })

return {
  world = true,
  background = 0x1a1c2cff,

  load = function(self)
    local st = moon.app.state
    st.score, st.lives, st.bombs, st.power = 0, 3, 2, 1
    self.world:spawn("ship", { x = 40, y = H / 2 })
    self.waves = kit.waves.new("stage1")
    self.points = {}
    for i = 1, 5 do self.points["r" .. i] = { W + 16, 20 + (i - 1) * 35 } end
    -- three layers of stars, moving at different speeds
    self.stars = {}
    local rng = moon.rng.new(7)
    for i = 1, 90 do
      self.stars[i] = { x = rng:float(W), y = rng:float(H), layer = 1 + i % 3 }
    end
  end,

  update = function(self, dt)
    for _, s in ipairs(self.stars) do
      s.x = s.x - s.layer * s.layer * 12 * dt
      if s.x < 0 then s.x = s.x + W end
    end
    for _, ev in ipairs(kit.waves.update(self.waves, dt, self.world, { points = self.points })) do
      if ev[1] == "wave" and ev[3] then moon.hud.banner(ev[3]) end
      if ev[1] == "done" then
        local best = moon.prefs.best("best_score", moon.app.state.score)
        moon.app.go("victory", { lines = { "Score " .. moon.app.state.score, best and "New best!" or "" } })
      end
    end
  end,

  draw = function(self)
    local g = moon.gfx
    for _, s in ipairs(self.stars) do
      g.set_color(({ 0x333c57ff, 0x566c86ff, 0x94b0c2ff })[s.layer])
      g.rect("fill", math.floor(s.x), math.floor(s.y), s.layer == 3 and 2 or 1, 1)
    end
    g.set_color("white")
  end,

  hud = function(self)
    local st = moon.app.state
    moon.hud.text(("Score %07d"):format(st.score), "top-left")
    moon.hud.text(("Lives %d  Bombs %d  Power %d"):format(st.lives, st.bombs, st.power), "top-right")
  end,
}
