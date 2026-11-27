-- The stage as waves (moon.kit.waves): spawn points r1..r5 are on the right edge (scenes/play.lua).
return {
  stage1 = {
    { delay = 1.5, banner = "Stage 1", spawn = { { "drone", 5, every = 0.5, at = "r2" } } },
    { delay = 2, spawn = { { "drone", 6, every = 0.4, at = "r4", props = { pattern = "sine" } } } },
    { wait = "clear", delay = 1, spawn = {
      { "drone", 4, every = 0.6, at = { "r1", "r5" }, props = { pattern = "dive" } },
      { "drone", 6, every = 0.3, at = "r3", props = { pattern = "sine", speed = 80 } },
    } },
    { wait = "clear", delay = 2, banner = "Warning", spawn = { { "tank", 1, at = "r3" } } },
    { wait = "clear", delay = 1, spawn = { { "drone", 12, every = 0.25, at = { "r1", "r2", "r3", "r4", "r5" }, props = { pattern = "sine" } } } },
  },
}
