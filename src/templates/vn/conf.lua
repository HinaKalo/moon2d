-- A visual novel on moon.dialogue: backgrounds, characters, choices that change variables,
-- branching endings, a backlog, and save slots (the built-in pause menu saves the story).
return {
  title = "{{title}}",
  identity = "{{identity}}",
  width = 320, height = 180, scale = 4,
  start = "story",
  hires_text = true,
  controls = {
    confirm = { "space", "enter", "z", "mouse:left", "pad:a" },
    log = { "l", "tab", "pad:y" },
    skip = { "ctrl", "pad:rb" },
  },
}
