-- A small action RPG built from moon.kit: stats, inventory, equipment, loot, a quest, AI.
return {
  title = "{{title}}",
  identity = "{{identity}}",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  controls = {
    attack = { "j", "z", "mouse:left", "pad:x" },
    interact = { "e", "pad:a" },
    potion = { "q", "pad:y" },
    bag = { "i", "tab", "pad:back" },
  },
  state = { gold = 0 },
}
