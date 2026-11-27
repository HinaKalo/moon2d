-- Lantern Village — the flagship example: a top-down RPG written the moon.app way (folders, no
-- main.lua). Shows moon.world prefabs, moon.level, moon.dialogue + moon.story, moon.kit (stats,
-- combat, abilities, inventory, loot, quests, ai), localization (English / 中文), day and night
-- with moon.fx.lights, built-in menus and save slots, moon.online (achievements, cloud save, a
-- rescue-time leaderboard) and an online co-op field on an authoritative server room.
return {
  title = "Lantern Village",
  identity = "moon2d-rpg",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  lang = "en",
  controls = {
    interact = { "e", "enter", "pad:a" },
    attack = { "j", "z", "mouse:left", "pad:x" },
    potion = { "q", "pad:y" },
  },
  state = { gold = 0 },
  menu = { { text_key = "ui.coop", scene = "coop" } },   -- an extra title-screen entry
  credits = { "Lantern Village", "", "A moon2d example", "", "Thanks for playing" },
  -- online features are off unless enabled here (or with `-- online` on the command line)
  online = { url = "http://127.0.0.1:7777", enabled = false },
  server = {
    port = 7777, room = "coop", players = 2,
    leaderboards = { rescue = { order = "asc" } },
  },
}
