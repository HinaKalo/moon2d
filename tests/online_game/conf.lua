-- Fixture for the backend process test (part of `zig build test`):
--   moon2d manifest tests/online_game/updates --version 2
--   moon2d serve tests/online_game --port 7793 --bots 1
-- The bot (main.lua) walks through moon.online against the server's built-in services.
return {
  title = "online test",
  width = 320,
  height = 180,
  online = { url = "http://127.0.0.1:7793" },
  server = {
    port = 7793,
    db = "online-test.db",
    config = { motd = "hello", double_xp = false },
    leaderboards = { arcade = { order = "desc" }, speedrun = { order = "asc" } },
    -- "/" catches everything else; paths with no file there fall through to the API routes
    static = { ["/updates/"] = "tests/online_game/updates", ["/"] = "tests/online_game/www" },
  },
}
