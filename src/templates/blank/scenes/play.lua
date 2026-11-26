-- The game scene: a world filled from levels/start.lua, a camera that follows the player.
-- Esc / Start opens the built-in pause menu (settings, rebinding, save slots).
return {
  world = true,
  level = "start",
  camera = { follow = "player", smooth = 10 },
  background = 0x1d2b53ff,

  load = function(self)
    moon.hud.banner("{{title}}", "arrows or WASD to move")
  end,

  hud = function(self)
    moon.hud.text("Esc: menu", "bottom-right", { color = 0x94b0c2ff })
  end,
}
