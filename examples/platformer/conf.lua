-- Green Hills — a small platformer, written the moon.app way (folders, no main.lua): an LDtk level
-- whose entities become prefabs, moon.platformer for the controls, procedural pixel art and
-- sounds, particles, built-in title/victory screens, replays (`-- play` skips the title).
return {
  title = "Green Hills",
  subtitle = "arrows/WASD move   space jump   down+jump drop",
  identity = "moon2d-platformer",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  controls = { jump = { "space", "z", "k", "pad:a" } },
}
