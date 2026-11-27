-- Fixture for the rollback process test (part of `zig build test`):
--   moon2d serve tests/net_rollback --port 7792 --bots 2 --net-sim 30,15,0
-- Each bot runs the whole simulation; the room relays inputs and compares state hashes.
return {
  title = "rollback test",
  width = 320,
  height = 180,
  server = { port = 7792, room = "duel", players = 2 },
}
