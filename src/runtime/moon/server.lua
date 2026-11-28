-- moon.server — what `moon2d serve <game>` runs.
--
-- The main VM is the lobby: it loads the game's folders, listens for WebSocket peers, greets them
-- (protocol and schema checks, reconnect tokens) and puts them in rooms. Each room is
-- server/rooms/<kind>.lua running in its own VM on its own thread (moon.netplay host).
--
--   conf.lua:  server = { port = 7777, room = "match", players = 2, tick_rate = 60 }
--   server/main.lua (optional): return { on_hello = fn(peer), on_message = fn(peer, msg), on_tick = fn(dt) }
--
-- Lobby protocol (moon.netplay.Session speaks it): hello -> welcome (id, token) | reject; join
-- { mode = "quick" | "create", code, kind } -> the peer is moved to a room, which answers "joined".
-- Quick match fills open rooms of the kind first; "create" makes a private room with a 4-letter code.

-- tokens: seat token -> room id (a held or taken seat); away: identity -> room id (a seat held for a
-- player who dropped: a new connection with that identity goes back to it)
local M = { peers = {}, rooms = {}, codes = {}, tokens = {}, away = {}, placed = {}, waiting = {} }

local netplay = require("moon.netplay")

local function conf() return moon.conf.server or {} end

local function new_token()
  local s = {}
  for i = 1, 16 do s[i] = string.format("%x", math.random(0, 15)) end
  return table.concat(s)
end

local function new_code()
  local letters = "ABCDEFGHJKLMNPQRSTUVWXYZ"
  for _ = 1, 100 do
    local code = ""
    for _ = 1, 4 do
      local i = math.random(1, #letters)
      code = code .. letters:sub(i, i)
    end
    if not M.codes[code] then return code end
  end
end

local lobby = {}

function lobby.on_event(_, ev)
  local peer = M.peers[ev.conn]
  if ev.type == "open" then
    M.peers[ev.conn] = { conn = ev.conn, state = "new" }
  elseif ev.type == "close" then
    M.peers[ev.conn] = nil
    M.placed[ev.conn] = nil
    M.waiting[ev.conn] = nil
  elseif ev.type == "returned" then
    -- its room ended (an error): the peer is the lobby's again and may ask for a room
    local p = M.placed[ev.conn]
    M.placed[ev.conn] = nil
    if p then
      p.state, p.room = "ready", nil
      M.peers[ev.conn] = p
      moon.net.send(ev.conn, { t = "room_lost" })
    else
      moon.net.close(ev.conn)
    end
  elseif ev.type == "message" and peer then
    M.handle(peer, ev.data)
  end
end

local custom = {}

function M.handle(peer, m)
  if m.t == "hello" then
    if m.v ~= netplay.PROTOCOL then
      moon.net.send(peer.conn, { t = "reject", reason = "protocol" })
      return
    end
    if m.schema ~= netplay.schema_hash() then
      moon.net.send(peer.conn, { t = "reject", reason = "version: please update the game" })
      return
    end
    peer.name, peer.state = m.name or "player", "ready"
    peer.identity = netplay.identity_of(m, M.backend)
    peer.token = (m.token and M.tokens[m.token]) and m.token or new_token()
    peer.compressed = netplay.agree(peer.conn, m.caps)
    moon.net.send(peer.conn, { t = "welcome", id = peer.conn, token = peer.token, caps = netplay.caps() })
    if custom.on_hello then custom.on_hello(peer) end
    -- a token from a running room, or a seat held for this identity: back into it
    local where = M.tokens[peer.token] or (peer.identity and M.away[peer.identity])
    if where and M.rooms[where] then M.place(peer, M.rooms[where]) end
  elseif m.t == "join" and peer.state == "ready" then
    local room
    if M.world_name and not m.code and m.mode ~= "create" then
      -- serve --world: everyone plays in the persistent world
      room = M.world_room and M.rooms[M.world_room]
      if not room then
        -- restarting after an error: placed as soon as it is back
        M.waiting[peer.conn] = true
        return
      end
      if (room.taken or room.count) >= room.max then
        moon.net.send(peer.conn, { t = "reject", reason = "world full" })
        return
      end
      M.place(peer, room)
      return
    end
    if m.code then
      room = M.rooms[M.codes[m.code:upper()] or -1]
      if not room then
        moon.net.send(peer.conn, { t = "reject", reason = "no room " .. tostring(m.code) })
        return
      end
    elseif m.mode == "create" then
      room = M.open_room(m.kind or conf().room or "match", true)
    else
      local kind = m.kind or conf().room or "match"
      for _, r in pairs(M.rooms) do
        if r.kind == kind and not r.private and (r.taken or r.count) < r.max and not r.started then
          if not room or r.id < room.id then room = r end
        end
      end
      room = room or M.open_room(kind, false)
    end
    M.place(peer, room)
  elseif m.t == "ping" then
    moon.net.send(peer.conn, { t = "pong", time = m.time })
  elseif custom.on_message then
    custom.on_message(peer, m)
  end
end

function M.open_room(kind, private)
  local code = private and new_code() or nil
  local max = conf().players or 4
  local id = moon.net.room_start(kind, { code = code, max = max })
  local r = { id = id, kind = kind, private = private, code = code, count = 0, taken = 0, max = max }
  M.rooms[id] = r
  if code then M.codes[code] = id end
  moon.sys.log("info", ("room %d (%s)%s opened"):format(id, kind, code and (" code " .. code) or ""))
  return r
end

---serve --world NAME: the persistent world room (kind conf server.world_room, default "world").
---new = start it afresh (--new-world: only the first time, never on a restart after an error).
function M.open_world(new)
  local kind = conf().world_room or "world"
  local max = conf().players or 16
  local id = moon.net.room_start(kind, { world = M.world_name, new = new or nil, seed = M.world_seed, max = max })
  local r = { id = id, kind = kind, world = true, count = 0, taken = 0, max = max, opened = moon.net.now() }
  M.rooms[id] = r
  M.world_room = id
  moon.sys.log("info", ("room %d (%s) runs world '%s'"):format(id, kind, M.world_name))
  -- peers that asked while it was restarting
  for conn in pairs(M.waiting) do
    local peer = M.peers[conn]
    if peer and peer.state == "ready" then M.place(peer, r) end
  end
  M.waiting = {}
  return r
end

-- the world room ended: after an error it comes back, waiting longer each time it fails quickly
local function world_closed(r)
  if M.world_room ~= r.id then return end
  M.world_room = nil
  if M.stopping then return end
  local ran = moon.net.now() - (r.opened or 0)
  M.world_backoff = (ran > 60 or not M.world_backoff) and 1 or math.min(30, M.world_backoff * 2)
  M.world_restart_at = moon.net.now() + M.world_backoff
  moon.sys.log("warn", ("world '%s' stopped%s; restarting in %d s"):format(M.world_name, r.crashed and " after an error" or "", M.world_backoff))
end

function M.place(peer, room)
  peer.state, peer.room = "room", room.id
  M.tokens[peer.token] = room.id
  room.count = room.count + 1
  -- counted as taken until the room says otherwise (a returning player's seat already is)
  if not (peer.identity and M.away[peer.identity] == room.id) then room.taken = (room.taken or 0) + 1 end
  if peer.identity then M.away[peer.identity] = nil end
  -- the join request first: the room's VM sees it before anything the peer sends next
  moon.net.room_send(room.id, { t = "join", conn = peer.conn, name = peer.name, token = peer.token, identity = peer.identity })
  netplay.assign(peer.conn, room.id)
  M.peers[peer.conn] = nil
  M.placed[peer.conn] = peer
end

---Main VM of `moon2d serve`.
function M.start(port)
  require("moon.app").load()
  local path = "server/main.lua"
  if moon.fs.exists(path) then custom = assert(loadfile(path))() or {} end
  math.randomseed(math.floor((moon.net.now() % 1) * 1e9) + (os.time and os.time() or 0)) -- tokens, codes
  local ok, err = moon.net.listen(port or conf().port or 7777)
  if ok == false then error("server: cannot listen on port " .. tostring(port or conf().port or 7777) .. ": " .. tostring(err), 0) end
  -- HTTP routes and services (accounts, saves, leaderboards, ...) unless conf server.backend = false
  local backend
  if conf().backend ~= false and moon.db.available() then
    backend = require("moon.backend").start({
      counts = function()
        local rooms, peers = 0, 0
        for _ in pairs(M.rooms) do rooms = rooms + 1 end
        for _ in pairs(M.peers) do peers = peers + 1 end
        return rooms, peers
      end,
      room_list = function()
        local out = {}
        for id, r in pairs(M.rooms) do
          out[#out + 1] = { id = id, kind = r.kind, players = r.count, max = r.max, private = r.private or false, started = r.started or false }
        end
        table.sort(out, function(a, b) return a.id < b.id end)
        return out
      end,
    })
  end
  M.backend = backend
  netplay.fallback = function(ev)
    if ev.type == "http" then
      if backend then backend.handle(ev) else moon.net.respond(ev.conn, 404, "no backend") end
    elseif ev.type == "room" then
      local r = M.rooms[ev.from]
      local d = ev.data or {}
      if r and d.t == "count" then r.count, r.taken, r.started, r.max = d.count, d.taken or d.count, d.started, d.max or r.max end
      if r and d.t == "crashed" then r.crashed = true end
      if d.t == "gone" then M.placed[d.conn] = nil end
      if d.t == "away" and d.identity then M.away[d.identity] = ev.from end
      if d.t == "back" and d.identity then M.away[d.identity] = nil end
      if d.t == "released" then
        if d.token and M.tokens[d.token] == ev.from then M.tokens[d.token] = nil end
        if d.identity and M.away[d.identity] == ev.from then M.away[d.identity] = nil end
      end
      if r and d.t == "closed" then
        if r.code then M.codes[r.code] = nil end
        M.rooms[ev.from] = nil
        -- seats of a room that ended are gone with it
        for k, id in pairs(M.tokens) do if id == ev.from then M.tokens[k] = nil end end
        for k, id in pairs(M.away) do if id == ev.from then M.away[k] = nil end end
        if r.world then world_closed(r) end
      end
      if custom.on_room then custom.on_room(ev.from, d) end
    else
      lobby.on_event(nil, ev)
    end
  end
  local sopts = moon._serve_opts or {}
  if sopts.world then
    M.world_name, M.world_seed = sopts.world, sopts.seed
    M.open_world(sopts.new_world)
  end
  function moon.update(dt)
    netplay.pump()
    if M.world_restart_at and moon.net.now() >= M.world_restart_at then
      M.world_restart_at = nil
      M.open_world(false)
    end
    if custom.on_tick then custom.on_tick(dt) end
  end
  function moon.quit() M.stopping = true end
  moon.sys.log("info", "server ready")
end

---A room VM: host server/rooms/<kind>.lua until it empties.
function M.room_main(room)
  require("moon.app").load()
  local args = moon.pack.decode(room.args)
  local path = "server/rooms/" .. room.kind .. ".lua"
  local def = moon.fs.exists(path) and assert(loadfile(path))() or { mode = "authoritative" }
  -- server/overrides.lua (optional, for whoever runs the server): { [kind] = { field = value },
  -- ["*"] = {...} } merged into room definitions, or function(def, kind, args)
  if moon.fs.exists("server/overrides.lua") then
    local o = assert(loadfile("server/overrides.lua"))()
    if type(o) == "function" then
      o(def, room.kind, args)
    elseif type(o) == "table" then
      for _, key in ipairs({ "*", room.kind }) do
        for k, v in pairs(o[key] or {}) do def[k] = v end
      end
    end
  end
  def.players = def.players or args.max
  -- the room of serve --world is persistent unless its definition says otherwise
  if args.world and def.persist == nil then def.persist = true end
  local host = netplay.host(def, { id = room.id, code = args.code, kind = room.kind, world = args.world, seed = args.seed, new = args.new })
  local idle = 0
  host.on_empty = function() idle = 0 end
  -- the lobby forgets peers that left from here, and learns which seats are held or free
  host.on_player_left = function(_, p) moon.net.lobby_send({ t = "gone", conn = p.conn }) end
  host.on_seat_away = function(_, p) moon.net.lobby_send({ t = "away", identity = p.identity }) end
  host.on_seat_back = function(_, p) moon.net.lobby_send({ t = "back", identity = p.identity }) end
  host.on_seat_released = function(_, p) moon.net.lobby_send({ t = "released", token = p.token, identity = p.identity }) end
  netplay.fallback = function(ev)
    if ev.type == "room" and ev.data and ev.data.t == "join" then
      host:join(ev.data.conn, ev.data)
      moon.net.lobby_send({ t = "count", count = host:count(), taken = host:taken(), started = host.started, max = host.max })
    end
  end
  -- on the way out: a persistent world saves (at once); after an error it keeps its last good save
  function moon.quit()
    if not host.persist then return end
    if moon._room.crashed then
      host:write_crash_log(moon._room.crash_reason)
      moon.net.lobby_send({ t = "crashed" })
    else
      host:save(true)
    end
  end
  local last_count, last_taken = -1, -1
  function moon.update(dt)
    netplay.pump()
    host:update(dt)
    if host:count() ~= last_count or host:taken() ~= last_taken then
      last_count, last_taken = host:count(), host:taken()
      moon.net.lobby_send({ t = "count", count = last_count, taken = last_taken, started = host.started, max = host.max })
    end
    -- empty: nobody online and no seat held for a player who may come back (rollback matches hold
    -- seats for good: they end once everyone is gone)
    if not host.persist and host:count() == 0 and (host:taken() == 0 or host.seat_grace == math.huge) then
      idle = idle + dt
      if idle > (def.linger or 30) then moon.sys.quit() end
    else
      idle = 0
    end
  end
end

return M
