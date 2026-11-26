-- Game settings. moon.app runs the folders (scenes/, entities/, levels/, assets/): no main.lua needed.
return {
  title = "{{title}}",
  identity = "{{identity}}",       -- save folder name
  width = 320, height = 180,       -- virtual resolution
  scale = 4,                       -- initial window size = width * scale
  start = "play",                  -- first scene after the title screen
  hires_text = true,               -- sharp text at any window size
}
