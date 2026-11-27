-- A two-player authoritative room: each player gets a hero; "ping" messages are echoed to all.
return {
  mode = "authoritative",
  players = 2,
  linger = 2,
  spawn_player = function(room, p)
    return room.world:spawn("hero", { x = 20 * p.index, y = 60 })
  end,
  on_message = function(room, p, msg)
    if msg.kind == "hi" then room:message(nil, { kind = "hi", from = p.name }) end
  end,
}
