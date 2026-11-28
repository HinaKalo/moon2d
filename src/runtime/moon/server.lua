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
local M = { peers = {}, rooms = {}, codes = {}, tokens = {}, away = {}, placed = {} }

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
      if r and d.t == "count" then r.count, r.taken, r.started = d.count, d.taken or d.count, d.started end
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
      end
      if custom.on_room then custom.on_room(ev.from, d) end
    else
      lobby.on_event(nil, ev)
    end
  end
  function moon.update(dt)
    netplay.pump()
    if custom.on_tick then custom.on_tick(dt) end
  end
  moon.sys.log("info", "server ready")
end

---A room VM: host server/rooms/<kind>.lua until it empties.
function M.room_main(room)
  require("moon.app").load()
  local args = moon.pack.decode(room.args)
  local path = "server/rooms/" .. room.kind .. ".lua"
  local def = moon.fs.exists(path) and assert(loadfile(path))() or { mode = "authoritative" }
  def.players = def.players or args.max
  local host = netplay.host(def, { id = room.id, code = args.code, kind = room.kind })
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
      moon.net.lobby_send({ t = "count", count = host:count(), taken = host:taken(), started = host.started })
    end
  end
  local last_count, last_taken = -1, -1
  function moon.update(dt)
    netplay.pump()
    host:update(dt)
    if host:count() ~= last_count or host:taken() ~= last_taken then
      last_count, last_taken = host:count(), host:taken()
      moon.net.lobby_send({ t = "count", count = last_count, taken = last_taken, started = host.started })
    end
    -- empty: nobody online and no seat held for a player who may come back (rollback matches hold
    -- seats for good: they end once everyone is gone)
    if host:count() == 0 and (host:taken() == 0 or host.seat_grace == math.huge) then
      idle = idle + dt
      if idle > (def.linger or 30) then moon.sys.quit() end
    else
      idle = 0
    end
  end
end

return M
