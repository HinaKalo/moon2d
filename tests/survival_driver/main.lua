-- End-to-end check of the large-world runtime, mounted over examples/survival (part of
-- `zig build test`):
--   moon2d examples/survival --mount tests/survival_driver --headless --frames 2400 -- play size 120 seed 5
-- Generates the island, chops a tree (props, drops, inventory), checks sleeping chunks, regrowth,
-- view culling, and a save/load round trip of terrain, props and entities. Errors fail the run.

moon.conf.app = true

local app = require("moon.app")
local inventory = moon.kit.inventory

local function check(cond, msg)
  if not cond then error("survival test: " .. msg, 2) end
end

local function wait(n)
  for _ = 1, n or 1 do coroutine.yield() end
end

local function cur() return app.current() end

local finished = false

local test = coroutine.wrap(function()
  wait(3)
  local play = cur()
  check(play._name == "play" and play.world, "starts in the play scene")
  local w = play.world
  check(w.terrain ~= nil, "the world has a terrain")
  local cols = w.terrain:size()
  check(cols == 120, "size argument used, got " .. cols)
  check(w:props():count() > 500, "props were scattered: " .. w:props():count())
  local p = w:find("player")
  check(p ~= nil, "player spawned")
  local name = w:terrain_at(p.x, p.y)
  check(name ~= "water", "player stands on land, got " .. tostring(name))

  -- far rabbits sleep, near ones run
  wait(2)
  local asleep, awake = 0, 0
  for _, r in ipairs(w:tagged("critter")) do
    if r:sleeping() then asleep = asleep + 1 else awake = awake + 1 end
  end
  check(asleep > 0, "rabbits far away are asleep (" .. asleep .. " asleep, " .. awake .. " awake)")
  check(w._n_active < #w.entities, "only part of the world is simulated")

  -- the view culls: far props and entities are not drawn
  check((w.props_drawn or 0) < w:props():count() / 4, "props drawn are culled to the view: " .. tostring(w.props_drawn))

  -- chop the nearest tree: walk to it (teleport), swing until it is a stump, collect the logs
  local tree = w:prop_near(p.x, p.y, 4000, "tree")
  check(tree ~= nil, "a tree exists")
  p:set_pos(tree.x, tree.y + 24)
  wait(2)
  local swings = 0
  while w:prop(tree.id) and w:prop(tree.id).name == "tree" and swings < 1500 do
    p.ctl = { x = 0, y = 0, act = true }
    wait(1)
    swings = swings + 1
  end
  local stump = w:prop(tree.id)
  check(stump and stump.name == "stump", "the tree became a stump after " .. swings .. " swings")
  wait(5)
  check(inventory.count(p.inv, "log") >= 2, "logs picked up: " .. inventory.count(p.inv, "log"))

  -- regrowth: the stump's timer turns it into a sapling, then a tree
  w:prop_timer(tree.id, 0.05)
  wait(5)
  check(w:prop(tree.id).name == "sapling", "stump regrew into a sapling, got " .. w:prop(tree.id).name)

  -- terrain edits follow into collision and pathing
  local cx, cy = w.terrain:cell_at(p.x + 64, p.y)
  w:set_terrain(cx, cy, "water")
  check(w.grid:get(cx, cy) == 0, "water is a wall for pathing")
  check(not w.physics:free(cx * 64 + 8, cy * 64 + 8, 8, 8), "water blocks bodies")

  -- save, change the world, load: terrain, props, the player's bag come back
  local props_hash, terrain_hash = w:props():hash(), w.terrain:hash()
  local logs = inventory.count(p.inv, "log")
  check(app.save_game("slot1"), "save slot1")
  w:set_terrain(cx, cy, "grass")
  w:hit_prop(w:props_near(p.x, p.y, 4000)[1], 99)
  inventory.remove(p.inv, "log", logs)
  check(app.load_game("slot1"), "load slot1")
  wait(40)
  local play2 = cur()
  check(play2 ~= play and play2._name == "play", "loading enters a fresh play instance")
  local w2 = play2.world
  check(w2:props():hash() == props_hash, "props restored exactly")
  check(w2.terrain:hash() == terrain_hash, "terrain restored exactly")
  check(w2.terrain:tile_size() == 64, "terrain tile size restored: " .. w2.terrain:tile_size())
  local pw, ph = w2.terrain:pixel_size()
  check(pw == 120 * 64 and ph == 120 * 64, "terrain covers the same area after loading")
  check(w2.grid:get(cx, cy) == 0, "path grid follows the loaded terrain")
  local p2 = w2:find("player")
  check(inventory.count(p2.inv, "log") == logs, "bag restored: " .. inventory.count(p2.inv, "log"))
  moon.save.remove("slot1")
  print(("survival test ok: %d props, %d entities, %d awake"):format(w2:props():count(), #w2.entities, w2._n_active))
  finished = true
  return "done"
end)

function moon.update()
  if finished then return end
  if test() == "done" then moon.sys.quit() end
end
