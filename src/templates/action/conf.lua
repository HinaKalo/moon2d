-- A side-view brawler on moon.action: frame-data moves, combo strings, cancels, dodges with
-- invulnerable frames, knockback, and waves of thugs.
return {
  title = "{{title}}",
  identity = "{{identity}}",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  controls = {
    attack = { "j", "z", "mouse:left", "pad:x" },
    heavy = { "k", "x", "mouse:right", "pad:y" },
    jump = { "space", "w", "pad:a" },
    dodge = { "l", "shift", "pad:rb" },
  },
  state = { score = 0 },
}
