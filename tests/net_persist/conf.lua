-- Fixture for the persistent world process tests (part of `zig build test`). Each step is one
-- `moon2d serve tests/net_persist --world t --port 7795 --save-dir .moon-test-save/persist` run:
--   1. --new-world --test-kill-after-saves 3      killed (exit 137) right after the 3rd save
--   2. -- check=pending                           the world loaded is the one saved last; exit 0
--   3. --test-kill-mid-save                       killed while writing a save, before it replaced
--                                                 the old one
--   4. -- check=done                              the world loaded is the last complete save
--   5. -- crash                                   the world room fails once; the lobby restarts it,
--                                                 it loads its last good save and finds its crash log
return {
  title = "net persist test",
  width = 320,
  height = 180,
  server = { port = 7795, world_room = "world", players = 4, backend = false },
}
