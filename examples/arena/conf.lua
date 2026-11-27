-- An online arena duel with rollback netcode (moon.netplay): the same simulation runs on every
-- client; inputs travel through the server, mispredictions roll back. Also playable 2P on one
-- keyboard. Run the server with `moon2d serve .` and start two clients.
return {
  title = "Moon Arena",
  identity = "moon-arena",
  width = 320, height = 180, scale = 4,
  start = "lobby",
  app = true,                -- main.lua only adds a bot hook; the folders still run through moon.app
  hires_text = true,
  controls = {
    -- player 1 (and the online player)
    p1_left = { "a", "pad:dpleft", "axis:leftx-" }, p1_right = { "d", "pad:dpright", "axis:leftx+" },
    p1_up = { "w", "pad:dpup", "axis:lefty-" }, p1_down = { "s", "pad:dpdown", "axis:lefty+" },
    p1_slash = { "f", "j", "pad:x" }, p1_dash = { "g", "k", "pad:a" },
    -- player 2 on the same keyboard
    p2_left = { "left" }, p2_right = { "right" }, p2_up = { "up" }, p2_down = { "down" },
    p2_slash = { "rshift", "pad2:x" }, p2_dash = { "rctrl", "pad2:a" },
  },
  online = { url = "ws://127.0.0.1:7777/ws" },
  server = { port = 7777, room = "duel", players = 2 },
}
