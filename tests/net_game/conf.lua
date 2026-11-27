-- Fixture for the multiplayer process test (part of `zig build test`):
--   moon2d serve tests/net_game --port 7791          the server (lobby + room VMs)
--   moon2d tests/net_game --headless --realtime --frames 1500 -- 7791 a    (and a second client)
return {
  title = "net test",
  width = 320,
  height = 180,
  server = { port = 7791, room = "match", players = 2 },
}
