-- Thugs arrive from both sides of the street (points named in scenes/play.lua).
return {
  street = {
    { delay = 1, banner = "Round 1", spawn = { { "thug", 2, every = 1.2, at = { "left", "right" } } } },
    { wait = "clear", delay = 1.5, banner = "Round 2", spawn = { { "thug", 4, every = 0.8, at = { "left", "right" } } } },
    { wait = "clear", delay = 1.5, banner = "Round 3", spawn = {
      { "thug", 3, every = 0.8, at = "left" },
      { "thug", 2, every = 1.5, at = "right", props = { health = { hp = 24, max = 24 }, speed = 30, points = 300 } },
    } },
  },
}
