-- Tower defense on moon.kit.td: build towers beside the road, start waves, don't let creeps through.
return {
  title = "{{title}}",
  identity = "{{identity}}",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  controls = {
    tower1 = { "1" }, tower2 = { "2" }, tower3 = { "3" },
    next_wave = { "space", "pad:y" },
    sell = { "x", "delete" },
  },
}
