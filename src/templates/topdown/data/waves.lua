-- Waves for moon.kit.waves: each starts when the previous one is cleared (wait = "clear").
-- Spawn points are named in scenes/play.lua.
return {
  arena = {
    { delay = 1, banner = "Wave 1", spawn = { { "bat", 5, every = 0.7, at = { "n", "s" } } } },
    { wait = "clear", delay = 2, banner = "Wave 2", spawn = { { "bat", 8, every = 0.5, at = { "e", "w" } } } },
    { wait = "clear", delay = 2, banner = "Wave 3", spawn = { { "bat", 12, every = 0.35, at = { "n", "e", "s", "w" } } } },
    { wait = "clear", delay = 2, banner = "Swarm", spawn = {
      { "bat", 10, every = 0.2, at = { "n", "s" } },
      { "bat", 10, every = 0.2, at = { "e", "w" }, props = { speed = 55 } },
    } },
  },
}
