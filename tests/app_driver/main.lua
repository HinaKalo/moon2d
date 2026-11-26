-- End-to-end check of moon.app, mounted over examples/starter (part of `zig build test`):
--   moon2d examples/starter --mount tests/app_driver --headless --frames 3000
-- Drives the real game: title -> play, pickups through triggers, save/load, pause, death -> game
-- over -> retry, and the hot-reload hand-over (persist + boot). Errors fail the run.

moon.conf.app = true -- run the folders with moon.app even though this main.lua exists

local app = require("moon.app")

local function check(cond, msg)
  if not cond then error("app test: " .. msg, 2) end
end

local function wait(n)
  for _ = 1, n or 1 do coroutine.yield() end
end

local function settle() wait(40) end -- longer than a fade transition

local function cur() return app.current() end

local test = coroutine.wrap(function()
  wait(2)
  check(cur()._name == "title", "starts on the title screen, got " .. tostring(cur()._name))

  app.new_game()
  settle()
  local play = cur()
  check(play._name == "play" and play.world, "new game opens the play scene")
  local w = play.world
  local p = w:find("player")
  check(p and p.health.hp == 5, "player spawned from the legend with prefab defaults")
  check(w:count("pickup") == 5, "five coins, got " .. w:count("pickup"))
  check(w:find("slime") ~= nil, "slime spawned")
  check(p:grounded(), "player stands on the floor")

  -- pick up a coin: put the player on it, gravity moves it through the trigger
  local coin = w:tagged("pickup")[1]
  p:set_pos(coin.x, coin.y + 2)
  wait(3)
  check(app.state.coins == 1, "coin collected through the trigger, coins = " .. tostring(app.state.coins))
  check(w:count("pickup") == 4, "coin removed")

  -- save, change things, load
  check(app.save_game("slot1"), "save slot1")
  w:find("slime"):kill()
  app.state.coins = 99
  check(app.load_game("slot1"), "load slot1")
  settle()
  local play2 = cur()
  check(play2 ~= play and play2._name == "play", "loading enters a fresh play instance")
  check(play2.world:find("slime") ~= nil, "slime is back after loading")
  check(app.state.coins == 1, "app state restored, coins = " .. tostring(app.state.coins))
  check(play2.world:count("pickup") == 4, "collected coin stays collected")
  local p2 = play2.world:find("player")
  check(math.abs(p2.x - p.x) < 0.001, "player position restored")
  check(p2.update ~= nil and p2:is("player"), "behavior reattached to loaded entities")

  -- pause: the world stops, back resumes
  app.push("pause")
  wait(2)
  check(cur()._name == "pause" and cur().modal, "pause screen on top")
  local slime = play2.world:find("slime")
  local sx = slime.x
  wait(10)
  check(slime.x == sx, "world frozen while paused")
  app.back()
  wait(10)
  check(slime.x ~= sx, "world runs again after resume")

  -- hot reload hand-over: persist, then boot again from moon.state
  local before = play2.world:hash()
  app.persist()
  check(moon.state._app and moon.state._app.scene == "play", "persist stores the play scene")
  app.boot()
  local play3 = cur()
  check(play3 ~= play2 and play3._name == "play", "boot after reload returns to the play scene")
  check(play3.world:hash() == before, "world restored exactly after reload")
  wait(2)

  -- death -> game over -> retry
  play3.world:find("player"):damage(99)
  settle()
  check(cur()._name == "gameover", "death leads to game over, got " .. tostring(cur()._name))
  wait(70)
  app.retry()
  settle()
  check(cur()._name == "play" and cur().world:count("pickup") == 5, "retry starts the level fresh: " .. tostring(cur()._name) .. " " .. tostring(cur().world and cur().world:count("pickup")))

  -- settings persist through prefs (restored at the end: this is the game's real settings file)
  local old_music = moon.prefs.get("audio.music")
  app.set_volume("music", 0.25)
  check(moon.prefs.get("audio.music") == 0.25, "music volume saved")
  check(math.abs(moon.audio.volume("music") - 0.25) < 0.001 or not moon.audio.available(), "music volume applied")
  moon.controls.rebind("jump", "key:k")
  check(moon.controls.actions.jump[1] == "key:k", "rebind replaces the keyboard binding")
  local has_pad = false
  for _, s in ipairs(moon.controls.actions.jump) do if s == "pad:a" then has_pad = true end end
  check(has_pad, "rebind keeps the gamepad binding")
  moon.controls.reset()
  check(moon.controls.actions.jump[1] == "space", "reset restores the defaults")

  if old_music then app.set_volume("music", old_music) else moon.prefs.set("audio.music", nil) moon.audio.set_volume("music", 1) end
  moon.save.remove("slot1")
  print("app test ok")
  return "done"
end)

function moon.update()
  if test() == "done" then moon.sys.quit() end
end
