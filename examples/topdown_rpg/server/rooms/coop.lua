-- The co-op room (moon2d serve): an authoritative world on the server. Players' heroes move by
-- their inputs; slimes think here; every cleared wave brings a bigger one.
local SPAWN = { { 40, 120 }, { 56, 120 } }
-- open ground for new slimes (no water, no trees)
local SLIME_SPOTS = { { 100, 64 }, { 180, 112 }, { 280, 80 }, { 300, 136 }, { 140, 140 }, { 72, 56 }, { 230, 140 }, { 320, 100 } }

return {
  mode = "authoritative",
  players = 2,
  level = "field",
  linger = 20,
  state = { wave = 1, cleared = 0 },

  spawn_player = function(room, p)
    local s = SPAWN[p.index] or SPAWN[1]
    return room.world:spawn("hero", { x = s[1], y = s[2], color = p.index == 1 and 0x41a6f6ff or 0xef7d57ff })
  end,

  on_start = function(room)
    room.world:on("death", function(e)
      if e.prefab == "slime" then
        room.state.cleared = room.state.cleared + 1
        room:message(nil, { kind = "wave", wave = room.state.wave, cleared = room.state.cleared })
      end
    end)
  end,

  on_tick = function(room)
    if room.world:count("slime") == 0 and room:count() > 0 then
      room.state.wave = room.state.wave + 1
      for i = 1, room.state.wave + 2 do
        local spot = SLIME_SPOTS[(room.state.wave * 3 + i) % #SLIME_SPOTS + 1]
        room.world:spawn("slime", { x = spot[1], y = spot[2] })
      end
      room:message(nil, { kind = "wave", wave = room.state.wave, cleared = room.state.cleared })
    end
  end,

  on_join = function(room, p)
    room:message(p, { kind = "wave", wave = room.state.wave, cleared = room.state.cleared })
  end,
}
