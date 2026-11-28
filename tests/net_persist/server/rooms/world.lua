-- A persistent world that changes every tick and saves five times a second. Before each save it
-- notes the content hash in pending.txt, after a completed save in done.txt (plain files next to
-- the save): a run killed after a save leaves pending = the save on disk, one killed in the middle
-- of a save leaves done = the save on disk.
local args = {}
for _, a in ipairs(moon.sys.args()) do
  local k, v = a:match("^(%w+)=(.*)$")
  if k then args[k] = v else args[a] = true end
end

local function hex(h) return ("%016x"):format(h) end

local function report(ok, msg)
  moon.sys.log(ok and "info" or "err", "persist check: " .. msg)
  moon.net.lobby_send({ t = "check", ok = ok, msg = msg })
end

local crash_flag = "worlds/t/crashed-once.txt"

return {
  mode = "authoritative",
  players = 4,
  -- the game's setting; server/overrides.lua (what an operator would change) makes it save five
  -- times a second, on the room's thread, also while nobody is online
  persist = { autosave = 60 },

  on_new_world = function(room, seed)
    room.state.n = 0
    room.state.seed = seed
    -- a fresh world: forget the crash test's traces of earlier runs
    moon.fs.remove_save(crash_flag)
    for _, name in ipairs(moon.fs.list_saves("worlds/t")) do
      if name:match("^crash%-%d+%.log$") then moon.fs.remove_save("worlds/t/" .. name) end
    end
  end,

  on_start = function(room)
    local dir = "worlds/" .. room.world_name .. "/"
    room.on_saving = function(_, h) moon.fs.write_raw(dir .. "pending.txt", hex(h)) end
    room.on_saved = function(_, h, ok) if ok then moon.fs.write_raw(dir .. "done.txt", hex(h)) end end
    if args.check then
      local want = moon.fs.read_raw(dir .. args.check .. ".txt")
      if not room.loaded_hash then
        report(false, "no world was loaded")
      elseif not want or want ~= hex(room.loaded_hash) then
        report(false, ("loaded %s, expected %s (%s.txt)"):format(hex(room.loaded_hash), tostring(want), args.check))
      else
        report(true, ("loaded %s = %s.txt (tick %d, n = %d)"):format(want, args.check, room.tick, room.state.n))
      end
    end
    if args.crash and moon.fs.read_raw(crash_flag) then
      -- the restarted room: back on the last good save, with a crash log next to it
      local logs = 0
      for _, name in ipairs(moon.fs.list_saves("worlds/t")) do
        if name:match("^crash%-%d+%.log$") then logs = logs + 1 end
      end
      local want = moon.fs.read_raw(dir .. "done.txt")
      if logs == 0 then
        report(false, "no crash log after the error")
      elseif not room.loaded_hash or hex(room.loaded_hash) ~= want then
        report(false, ("after the restart loaded %s, last good save %s"):format(room.loaded_hash and hex(room.loaded_hash) or "nothing", tostring(want)))
      else
        report(true, ("restarted after an error on the last good save %s (%d crash log)"):format(want, logs))
      end
    end
  end,

  on_tick = function(room)
    room.state.n = room.state.n + 1
    if args.crash and not moon.fs.read_raw(crash_flag) and room.saves >= 2 then
      moon.fs.write_raw(crash_flag, "yes")
      error("test: the world room fails on purpose")
    end
  end,
}
