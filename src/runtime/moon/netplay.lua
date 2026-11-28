-- moon.netplay — online play on top of moon.net: client sessions, room hosts, and two ways to
-- keep worlds in sync.
--
-- Authoritative (any genre, any player count): the server's room runs the world; clients send
-- inputs and mirror the world from delta snapshots. The local player's entity is predicted with
-- the same apply_input the server uses, then corrected; other entities are interpolated ~100 ms
-- behind. Discrete actions go as messages the room checks.
--
-- Rollback (2-4 players, action/fighting): every client runs the whole simulation; the server
-- relays inputs; a client predicts missing inputs and, when the real ones arrive, restores a world
-- snapshot and re-simulates. State hashes catch desyncs.
--
-- Client:
--   local s = moon.netplay.connect("ws://127.0.0.1:7777/ws", { name = "Ada" })
--   s:join({ mode = "quick" })                       -- or { mode = "create" } / { code = "ABCD" }
--   each tick: moon.netplay.pump(); s:send_input({ x = ..., y = ..., fire = ... })
--   s.world (authoritative mirror) / s:rollback_world() ; s.on = { joined = fn, message = fn, ... }
-- Room (server/rooms/<kind>.lua, or moon.netplay.host for a listen server / tests):
--   return { mode = "authoritative", players = 4, world = { gravity = 0 }, level = "arena",
--            spawn_player = function(room, p) return room.world:spawn("hero", { x = 40 * p.index, y = 80 }) end,
--            on_message = function(room, p, msg) ... end }
-- Shared rules: the player prefab's apply_input(e, input, dt) moves it (server and prediction).

local pack = moon.pack

local M = { PROTOCOL = 1, handlers = {}, sessions = {}, hosts = {} }

---Deflate messages of 1 KB and more once both sides said they can (hello / welcome caps.z).
---Set to false before connecting / hosting to keep every message uncompressed.
M.compress = true

---What this side announces in hello / welcome.
function M.caps()
  return { z = M.compress or nil }
end

---This install's device key (prefs `net.device`, created on first use). Servers never see it
---raw in their records: they keep a hash of it as the player's identity ("d:..."), which brings a
---player back to their seat (and, in persistent rooms, their character) from a new connection.
function M.device()
  local d = moon.prefs.get("net.device")
  if type(d) ~= "string" or #d < 16 then
    d = moon.crypto.token(16)
    moon.prefs.set("net.device", d)
  end
  return d
end

local function host_of(url)
  return type(url) == "string" and url:match("^%a+://([^/:]+)") or nil
end

---Who a hello comes from: "u:<id>" for a signed-in account the server's moon.backend knows,
---"d:<hash>" for a device key, nil otherwise (then only the seat token identifies the player).
function M.identity_of(m, backend)
  if backend and type(m.session) == "string" and backend.user_for_token then
    local u = backend.user_for_token(m.session)
    if u and u.id then return "u:" .. tostring(u.id) end
  end
  if type(m.device) == "string" and #m.device >= 16 and #m.device <= 128 then
    return "d:" .. moon.crypto.sha256("moon.netplay.device:" .. m.device):sub(1, 32)
  end
  return nil
end

---Turn compression on for a connection when the other side announced it (server: on hello;
---client: on welcome).
function M.agree(conn, caps)
  if M.compress and type(caps) == "table" and caps.z then
    moon.net.configure(conn, { compress = true })
    return true
  end
  return false
end

-- ------------------------------------------------------------------ event routing

---Route a connection's events to `handler` (an object with :on_event(ev)).
function M.route(conn, handler) M.handlers[conn] = handler end
function M.unroute(conn) M.handlers[conn] = nil end

---Move a connection's events to another VM (moon.net.assign). Events of this pump's batch that
---come after the move follow it (moon.net.requeue), so nothing a client sent is lost on the way.
function M.assign(conn, room)
  M._moved = M._moved or {}
  M._moved[conn] = M._moved[conn] or {}
  return moon.net.assign(conn, room)
end

---Poll moon.net once and hand every event to its connection's handler. Call once per tick
---(moon.app does when a session or host exists). Returns events nobody handled.
function M.pump()
  local rest = {}
  M._moved = nil
  for _, ev in ipairs(moon.net.poll()) do
    local conn = ev.type ~= "http" and ev.type ~= "room" and ev.conn or nil
    local later = conn and M._moved and M._moved[conn]
    if later then
      later[#later + 1] = ev
    else
      local h = conn and M.handlers[conn]
      if h then
        h:on_event(ev)
      elseif M.fallback then
        M.fallback(ev)
      else
        rest[#rest + 1] = ev
      end
    end
  end
  if M._moved then
    for conn, list in pairs(M._moved) do
      if #list > 0 then moon.net.requeue(conn, list) end
    end
    M._moved = nil
  end
  return rest
end

---Hash of everything both sides must agree on: the protocol, components and prefab names.
function M.schema_hash()
  local parts = { M.PROTOCOL }
  local comps, prefabs = {}, {}
  for name, c in pairs(moon.world.components) do comps[#comps + 1] = name .. (c.sync and "+" or "") end
  for name in pairs(moon.world.prefabs) do prefabs[#prefabs + 1] = name end
  table.sort(comps)
  table.sort(prefabs)
  parts[#parts + 1] = table.concat(comps, ",")
  parts[#parts + 1] = table.concat(prefabs, ",")
  return pack.hash(parts)
end

-- ------------------------------------------------------------------ replication

local default_sync = { "x", "y", "flip", "vel", "anim", "health", "state", "hidden", "color", "scale", "angle" }

-- the field list of an entity's prefab (its `sync`, inherited through extends, plus x and y; or
-- the defaults) and the components declared with sync = true. One table per prefab: moon.replica
-- recognizes it, and fields that are nil or functions on an entity are simply not sent.
local field_lists = setmetatable({}, { __mode = "k" })
local function sync_fields(e)
  local mt = getmetatable(e)
  local list = mt and field_lists[mt]
  if list then return list end
  list = {}
  local seen = {}
  local function add(k)
    if not seen[k] then
      seen[k] = true
      list[#list + 1] = k
    end
  end
  local own = e.sync
  if type(own) == "table" then
    for _, k in ipairs(own) do add(k) end
    add("x")
    add("y")
  else
    for _, k in ipairs(default_sync) do add(k) end
  end
  local comps = {}
  for name, c in pairs(moon.world.components) do
    if c.sync then comps[#comps + 1] = name end
  end
  table.sort(comps)
  for _, name in ipairs(comps) do add(name) end
  if mt then field_lists[mt] = list end
  return list
end
M.sync_fields = sync_fields

local function synced(e)
  return not (e._dead or e.transient) and e.net ~= false
end
M.synced = synced

-- per prefab (resolved metatable): field list and net settings, read once
local net_kinds = setmetatable({}, { __mode = "k" })
local function net_kind(e)
  local mt = getmetatable(e)
  local k = mt and net_kinds[mt]
  if k then return k end
  k = { fields = sync_fields(e), net = e.net ~= false, always = e.net_always == true, priority = e.net_priority }
  if mt then net_kinds[mt] = k end
  return k
end

---Put a world's synced entities into a moon.replica frame (Host:update does this every send).
---net, net_always and net_priority come from the prefab, or from the entity itself when set there.
function M.replicate(rep, world)
  rep:frame()
  local put = rep.put
  for _, e in ipairs(world.entities) do
    if not (rawget(e, "_dead") or rawget(e, "transient")) then
      local k = net_kind(e)
      local net = rawget(e, "net")
      if net == nil then net = k.net end
      if net then
        local always = rawget(e, "net_always")
        if always == nil then always = k.always end
        put(rep, e, k.fields, always == true, rawget(e, "net_priority") or k.priority)
      end
    end
  end
  rep:finish()
end

-- ------------------------------------------------------------------ client session

local Session = {}
Session.__index = Session
M.Session = Session

---Connect to a server. opts: name, token (reconnect), latency/jitter (simulation), world (a
---moon.world to mirror into; default: a new one), interp (seconds behind, 0.1), device (identity
---key: default this install's M.device(); false sends none, a string uses that one; two sessions in
---one process need different ones to be different players).
---A signed-in moon.online account is announced (its session) only to the server moon.online talks to.
function M.connect(url, opts)
  opts = opts or {}
  local conn = moon.net.connect(url, opts)
  local s = M.session(conn, opts)
  s.url, s.net_opts = url, opts
  s.auto_reconnect = opts.reconnect ~= false
  if opts.device ~= false then s.device = type(opts.device) == "string" and opts.device or M.device() end
  local online = moon.online
  if opts.account ~= false and online and online.ready and online.token and host_of(online.url) == host_of(url) then
    s.account_session = online.token
  end
  return s
end

---A session over an existing connection (moon.net.loopback for listen servers and tests).
function M.session(conn, opts)
  opts = opts or {}
  local s = setmetatable({
    conn = conn, name = opts.name or "player", token = opts.token, state = "connecting",
    world = opts.world or moon.world.new(opts.world_opts or { side = "client" }), interp = opts.interp or 0.1,
    seq = 0, history = {}, server_tick = 0, tick_dt = moon.sys.tick_dt(), on = opts.on or {},
    rtt = 0, you = nil, rollback = nil, queue = {},
  }, Session)
  s.world.mirror = true
  M.route(conn, s)
  M.sessions[#M.sessions + 1] = s
  return s
end

function Session:send(msg) return moon.net.send(self.conn, msg) end

function Session:emit(name, ...)
  local f = self.on[name]
  if f then return f(self, ...) end
end

---Ask the server for a room: { mode = "quick" | "create", code = "ABCD", kind = "match" }.
function Session:join(opts)
  self.want_join = opts or { mode = "quick" }
  if self.state == "ready" then self:send({ t = "join", mode = self.want_join.mode, code = self.want_join.code, kind = self.want_join.kind }) end
end

---Send a custom message to the room (it receives on_message(room, player, data)).
function Session:message(data) self:send({ t = "msg", data = data }) end

---Call an RPC the entity's prefab declares (rpc = { name = fn(e, room, p, args) }) on the server.
---Only the entity's owner may, unless the prefab lists the name in rpc_public.
function Session:rpc(entity, name, args)
  local id = type(entity) == "table" and entity.id or entity
  self:send({ t = "rpc", id = id, name = name, args = args })
end

---Leave for good: the server frees the seat at once (no grace period for a reconnect).
function Session:close()
  self.leaving = true
  self:send({ t = "bye" })
  moon.net.close(self.conn)
  self.state = "closed"
end

---Open a new connection to the same server with this session's seat token: the server puts it
---back in its room, on its old seat and entity. Sessions from connect() do this by themselves when
---the connection drops while in a room (opts.reconnect = false turns that off).
function Session:reconnect()
  if not self.url then return false end
  moon.net.close(self.conn)
  M.unroute(self.conn)
  self.conn = moon.net.connect(self.url, self.net_opts)
  M.route(self.conn, self)
  self.state = "connecting"
  self.reconnects = (self.reconnects or 0) + 1
  return true
end

function Session:on_event(ev)
  if ev.type == "open" then
    self.state = "hello"
    self:send({ t = "hello", v = M.PROTOCOL, schema = M.schema_hash(), name = self.name, token = self.token, caps = M.caps(),
                device = self.device, session = self.account_session })
  elseif ev.type == "close" then
    if self.state == "rejected" or self.state == "kicked" then return end
    local was_in_room = self.room ~= nil and self.state ~= "closed"
    self.state, self.reason = "closed", ev.reason
    self:emit("closed", ev.reason)
    if was_in_room and self.auto_reconnect and not self.leaving then
      self.retry_in = 1.0 -- seconds; Session:update counts it down
    end
  elseif ev.type == "message" then
    self:handle(ev.data)
  end
end

function Session:handle(m)
  local t = m.t
  if t == "welcome" then
    self.state, self.id, self.token = "ready", m.id, m.token
    self.compressed = M.agree(self.conn, m.caps)
    self:emit("welcome", m)
    if self.want_join then self:join(self.want_join) end
  elseif t == "reject" then
    self.state, self.reason = "rejected", m.reason
    self:emit("rejected", m.reason)
  elseif t == "joined" then
    self.room, self.index, self.mode, self.code = m.room, m.index, m.mode, m.code
    self.state = "joined"
    -- back on a held seat: number inputs after the last one the server applied (a new process starts
    -- from 0; a reconnecting session is past it already)
    if m.resumed and m.ack and m.ack > self.seq then self.seq = m.ack end
    self.resumed = m.resumed or false
    self:emit("joined", m)
  elseif t == "kicked" then
    -- another connection took this seat (the same player from elsewhere), or the room removed us
    self.state, self.reason, self.leaving = "kicked", m.reason, true
    self:emit("kicked", m.reason)
  elseif t == "away" then
    self:emit("away", m.index)
  elseif t == "rejoined" then
    self:emit("rejoined", m.index)
  elseif t == "snap" then
    self:apply_snapshot(m)
  elseif t == "start" then
    self:start_rollback(m)
  elseif t == "ri" then
    if self.rollback then self.rollback:remote_input(m.p, m.tick, m.input) end
  elseif t == "desync" then
    self.desyncs = (self.desyncs or 0) + 1
    self:emit("desync", m.tick)
  elseif t == "rpc_refused" then
    self:emit("rpc_refused", m.id, m.name)
  elseif t == "synced" then
    self.synced = (self.synced or 0) + 1
    self:emit("synced", m.tick)
  elseif t == "pong" then
    self.rtt = moon.net.now() - (m.time or moon.net.now())
  elseif t == "msg" then
    self:emit("message", m.data, m.from)
  elseif t == "left" then
    self:emit("left", m.index, m.reason)
  elseif t == "room_lost" then
    -- the room ended under us (an error on the server): back in the lobby, ask again
    self.room, self.state, self.history = nil, "ready", {}
    self:emit("room_lost")
    if self.want_join then self:join(self.want_join) end
  end
end

function Session:ping() self:send({ t = "ping", time = moon.net.now() }) end

---Connection numbers for overlays: rtt (ms), kb/s in and out, pending inputs, rollback counts.
function Session:stats()
  local st = moon.net.stats(self.conn) or {}
  local now_t = moon.net.now()
  local prev = self._rate or { t = now_t, i = st.bytes_in or 0, o = st.bytes_out or 0, kin = 0, kout = 0 }
  if now_t - prev.t >= 1 then
    prev = { t = now_t, i = st.bytes_in or 0, o = st.bytes_out or 0,
             kin = ((st.bytes_in or 0) - prev.i) / 1024 / (now_t - prev.t),
             kout = ((st.bytes_out or 0) - prev.o) / 1024 / (now_t - prev.t) }
  end
  self._rate = prev
  local r = self.rollback
  return {
    state = self.state, rtt = math.floor(self.rtt * 1000 + 0.5), kb_in = prev.kin, kb_out = prev.kout,
    pending = #self.history, entities = #self.world.entities,
    rollbacks = r and r.rollbacks or 0, resim = r and r.resim_ticks or 0,
    lag = r and (r.tick - r.confirmed - 1) or 0,
  }
end

---A small network overlay (call from a scene's ui or hud): state, ping, bandwidth, prediction.
---opts: dy (offset), verbose (prediction details). Compact by default: "42 ms  1.2/0.8 kB/s".
function Session:draw_stats(anchor, opts)
  opts = opts or {}
  local s = self:stats()
  local text = ("%d ms  %.1f/%.1f kB/s"):format(s.rtt, s.kb_in, s.kb_out)
  if self.state ~= "joined" then text = self.state .. "  " .. text end
  if self.rollback then
    text = text .. ("  rb %d"):format(s.rollbacks)
    if opts.verbose then text = text .. ("  behind %d"):format(s.lag) end
  elseif opts.verbose then
    text = text .. ("  unacked %d  ents %d"):format(s.pending, s.entities)
  end
  moon.hud.text(text, anchor or "top-right", { size = 10, dy = opts.dy, color = opts.color or 0x94b0c2ff })
end

-- authoritative mirror ----------------------------------------------------------------------------

function Session:apply_snapshot(m)
  local w = self.world
  self.server_tick = m.tick
  self.you = m.you or self.you
  if m.full then
    for _, e in ipairs({ table.unpack(w.entities) }) do
      if not (m.ents and m.ents[e.id]) then e:kill() end
    end
  end
  -- destroyed on the server (on_destroy runs), or only out of this client's view (vanish)
  for _, id in ipairs(m.gone or {}) do
    local e = w:get(id)
    if e then e:kill() end
  end
  for _, id in ipairs(m.out or {}) do
    local e = w:get(id)
    if e then e:vanish("out") end
  end
  if m.gone or m.out then w:flush() end
  local now_t = m.tick * self.tick_dt
  for id, f in pairs(m.ents or {}) do
    local e = w:get(id)
    if not e then
      local props = {}
      for k, v in pairs(f) do if k ~= "prefab" and k ~= "_nil" then props[k] = v end end
      props.id = id
      e = w:spawn(f.prefab, props)
      for _, k in ipairs(f._nil or {}) do e[k] = nil end
      e._remote = id ~= self.you
      e._interp = { { t = now_t, x = e.x, y = e.y } }
    else
      local own = id == self.you
      for k, v in pairs(f) do
        if k ~= "prefab" and k ~= "_nil" and not (k == "x" or k == "y") then e[k] = v end
      end
      for _, k in ipairs(f._nil or {}) do e[k] = nil end
      if own then
        if f.x then e._sx = f.x end
        if f.y then e._sy = f.y end
      else
        local last = e._interp[#e._interp]
        e._interp[#e._interp + 1] = { t = now_t, x = f.x or last.x, y = f.y or last.y }
        while #e._interp > 30 do table.remove(e._interp, 1) end
      end
    end
  end
  -- prediction: server state for our entity, then the inputs it has not seen yet
  local me = self.you and w:get(self.you)
  if me and m.ack then
    if me._sx then me:set_pos(me._sx, me._sy or me.y) end
    me._sx, me._sy = nil, nil
    local keep = {}
    for _, h in ipairs(self.history) do
      if h.seq > m.ack then keep[#keep + 1] = h end
    end
    self.history = keep
    if me.apply_input then
      for _, h in ipairs(self.history) do me:apply_input(h.input, self.tick_dt) end
    end
  end
  self:emit("snapshot", m)
end

---Send this tick's input; the local entity predicts it at once.
function Session:send_input(input)
  if self.rollback then return self.rollback:local_input(input) end
  if self.state ~= "joined" then return end
  self.seq = self.seq + 1
  -- `view`: the server tick this client is showing (others are interpolated behind): rewind target
  local view = math.floor(self.server_tick - self.interp / self.tick_dt + 0.5)
  self:send({ t = "in", seq = self.seq, input = input, view = view })
  self.history[#self.history + 1] = { seq = self.seq, input = input }
  if #self.history > 120 then table.remove(self.history, 1) end
  local me = self.you and self.world:get(self.you)
  if me and me.apply_input then me:apply_input(input, self.tick_dt) end
end

---Advance the mirror one tick: remote entities move to their interpolated positions, animations
---and lifetimes advance (no game logic: the server owns it).
function Session:update(dt)
  -- ping once a second while connected (rtt for overlays and lag-aware games)
  if self.state == "joined" or self.state == "ready" then
    self._ping_t = (self._ping_t or 0) + dt
    if self._ping_t >= 1 then
      self._ping_t = 0
      self:ping()
    end
  end
  if self.retry_in then
    self.retry_in = self.retry_in - dt
    if self.retry_in <= 0 then
      self.retry_in = nil
      if (self.reconnects or 0) < (self.max_reconnects or 10) then self:reconnect() end
    end
  end
  if self.rollback then return self.rollback:update() end
  self.server_tick = self.server_tick + 1
  local target = self.server_tick * self.tick_dt - self.interp
  for _, e in ipairs(self.world.entities) do
    local b = e._interp
    if e._remote and b and #b > 0 then
      local x, y = b[#b].x, b[#b].y
      for i = #b - 1, 1, -1 do
        if b[i].t <= target then
          local a, c = b[i], b[i + 1]
          local k = (c.t > a.t) and math.min(1, math.max(0, (target - a.t) / (c.t - a.t))) or 1
          x, y = a.x + (c.x - a.x) * k, a.y + (c.y - a.y) * k
          break
        end
      end
      if target < b[1].t then x, y = b[1].x, b[1].y end
      e.x, e.y = x, y
    end
  end
  self.world:update(dt)
end

-- ------------------------------------------------------------------ rollback (client side)

local Rollback = {}
Rollback.__index = Rollback
M.Rollback = Rollback

---step(world, inputs, dt): advance the simulation one tick with every player's input
---(inputs[index]). Called by the session when the server says "start".
function Session:start_rollback(m)
  local def = self.rollback_def or {}
  self.rollback = M.rollback({
    world = self.world, players = m.players, me = m.index, delay = def.delay or 2,
    step = def.step or function(w, inputs, dt) w:update(dt) end,
    setup = def.setup, seed = m.seed,
    send = function(tick, input) self:send({ t = "ri", tick = tick, input = input }) end,
    send_hash = function(tick, h) self:send({ t = "hash", tick = tick, h = h }) end,
  })
  self.world.mirror = false
  self:emit("start", m)
end

---Rollback options for this session (before the match starts): { step = fn, setup = fn, delay = 2 }.
function Session:use_rollback(def) self.rollback_def = def end

function Session:rollback_world() return self.rollback and self.rollback.world end

---A rollback simulation (also usable without a session, e.g. local tests).
function M.rollback(opts)
  local r = setmetatable({
    world = opts.world, players = opts.players, me = opts.me, delay = opts.delay or 2,
    step = opts.step, send = opts.send, send_hash = opts.send_hash, dt = moon.sys.tick_dt(),
    tick = 0, inputs = {}, used = {}, snaps = {}, confirmed = -1, last = {}, window = 60,
    rollbacks = 0, resim_ticks = 0, hashes = {}, stalls = 0,
    -- never run more than this many ticks past the latest input from every other player: a
    -- faster machine waits instead of predicting beyond what it could still roll back
    max_ahead = opts.max_ahead or 10, remote_latest = {},
  }, Rollback)
  for p = 1, r.players do
    r.inputs[p] = {}
    r.last[p] = {}
  end
  -- every client starts from the same empty world: the tick counter and ids are part of the
  -- state (a session's world may have been ticking while it waited for the match)
  r.world:clear()
  r.world.tick, r.world.next_id = 0, 1
  if opts.setup then opts.setup(r.world, r.players, opts.seed) end
  -- the first `delay` ticks have known empty inputs
  for p = 1, r.players do
    for t = 0, r.delay - 1 do r.inputs[p][t] = {} end
  end
  return r
end

function Rollback:local_input(input)
  local t = self.tick + self.delay
  -- one input per tick, the first one: it may already be on its way to the others
  if self.inputs[self.me][t] ~= nil then return end
  self.inputs[self.me][t] = input
  if self.send then self.send(t, input) end
end

function Rollback:remote_input(p, tick, input)
  if p == self.me then return end
  self.inputs[p][tick] = input
  if tick > (self.remote_latest[p] or -1) then self.remote_latest[p] = tick end
  local used = self.used[tick] and self.used[tick][p]
  if tick < self.tick and used ~= nil and pack.encode(used) ~= pack.encode(input) then
    self:resimulate(tick)
  end
end

local function input_for(r, p, t)
  local real = r.inputs[p][t]
  if real ~= nil then return real, true end
  -- predict: the latest real input we have for that player
  for back = t - 1, math.max(0, t - r.window), -1 do
    local x = r.inputs[p][back]
    if x ~= nil then return x, false end
  end
  return {}, false
end

function Rollback:simulate_one()
  local t = self.tick
  self.snaps[t] = self.world:snapshot()
  local set = {}
  for p = 1, self.players do set[p] = input_for(self, p, t) end
  self.used[t] = set
  self.step(self.world, set, self.dt)
  self.tick = t + 1
  -- forget what can no longer be rolled back to
  local old = self.tick - self.window - 2
  self.snaps[old], self.used[old] = nil, nil
  for p = 1, self.players do self.inputs[p][old - self.window] = nil end
end

function Rollback:resimulate(from)
  if not self.snaps[from] then return end
  local target = self.tick
  self.world:restore(self.snaps[from])
  self.tick = from
  self.rollbacks = self.rollbacks + 1
  while self.tick < target do
    self.resim_ticks = self.resim_ticks + 1
    self:simulate_one()
  end
end

---Move the confirmed frontier over ticks whose inputs are all real (mispredictions were already
---re-simulated when the real input arrived). Every `hash_every` confirmed ticks the state after
---that tick is hashed and reported, so the server can compare clients.
function Rollback:confirm()
  while self.confirmed + 1 < self.tick do
    local t = self.confirmed + 1
    for p = 1, self.players do
      if self.inputs[p][t] == nil then return end
    end
    self.confirmed = t
    if t % (self.hash_every or 60) == 0 and self.send_hash then
      local after = self.snaps[t + 1] or (t + 1 == self.tick and self.world:snapshot())
      if after then
        local h = pack.hash(after)
        self.hashes[t] = h
        self.send_hash(t, h)
      end
    end
  end
end

---Advance one tick (after local_input).
function Rollback:update()
  -- how far ahead of the slowest other player's inputs this client would get
  local frontier = math.huge
  for p = 1, self.players do
    if p ~= self.me then frontier = math.min(frontier, self.remote_latest[p] or (self.delay - 1)) end
  end
  if frontier ~= math.huge and self.tick - frontier > self.max_ahead then
    self.stalls = self.stalls + 1
    self:confirm()
    return
  end
  self:simulate_one()
  self:confirm()
end

-- ------------------------------------------------------------------ room host (server side)

local Host = {}
Host.__index = Host
M.Host = Host

---A room: the definition from server/rooms/<kind>.lua (or a table), running in this VM.
---Rooms on a server get their own VM (moon.server); a listen server or a test calls this directly.
function M.host(def, opts)
  opts = opts or {}
  local h = setmetatable({
    def = def, mode = def.mode or "authoritative", max = def.players or 4, players = {}, by_conn = {},
    tick = 0, time = 0, send_every = def.send_every or 2, started = false, code = opts.code, kind = opts.kind or "room",
    hashes = {}, state = moon.pack.copy(def.state or {}), id = opts.id or 0,
  }, Host)
  h.seat_grace = M.seat_grace(def, h.mode)
  if h.mode == "authoritative" or def.world then
    local wopts = {}
    for k, v in pairs(type(def.world) == "table" and def.world or {}) do wopts[k] = v end
    wopts.side = wopts.side or "server"
    h.world = moon.world.new(wopts)
    if def.level then h.level = moon.level.load(h.world, def.level) end
    -- snapshots: each field encoded once per send, compared natively (moon.replica)
    local sleep = def.net_sleep == true and 30 or def.net_sleep or 0
    h.replica = moon.replica.new({ sleep = sleep, rescan = def.net_rescan or 4 })
    h.world.on_vanished = function(e) h.replica:vanish(e.id) end
  end
  h.persist = M.persist_opts(def)
  local fresh = false
  if h.persist then
    h.world_name = tostring(opts.world or def.world_name or h.kind):gsub("[^%w_%-]", "_")
    h.records, h.since_save, h.saves = {}, 0, 0
    if opts.new or not h:load_save() then
      fresh = true
      h.seed = opts.seed or def.seed or tonumber(moon.crypto.token(3), 16)
      h.created = M.wall_time()
      if def.on_new_world then def.on_new_world(h, h.seed) end
      moon.sys.log("info", ("room %d: new world '%s' (seed %d)"):format(h.id, h.world_name, h.seed))
    end
  end
  if def.on_start then def.on_start(h) end
  -- a new world exists on disk from the start
  if fresh then h:save() end
  M.hosts[#M.hosts + 1] = h
  return h
end

-- ------------------------------------------------------------------ persistent rooms

---Seconds since 1970 where the platform has a clock (record times, save metadata).
function M.wall_time()
  return os.time and os.time() or math.floor(moon.net.now())
end

local persist_defaults = { autosave = 60, save_on_empty = true, pause_when_empty = true, keep_records = true, verify = true, async = true }

---The persistence options of a room definition, or nil. def.persist = true, or a table:
---  autosave = seconds between saves while players are in (60; 0 = only on empty and on exit)
---  save_on_empty = save when the last player leaves (true)
---  pause_when_empty = the world does not run while nobody is online (true)
---  keep_records = a player's character is kept when their seat is released, and comes back when
---    the same identity joins again (true)
---  verify = check the save's content hash when loading (true)
---  async = write saves on a background thread (true; the save on exit is always written at once)
function M.persist_opts(def)
  local p = def.persist
  if not p then return nil end
  local out = {}
  for k, v in pairs(persist_defaults) do out[k] = v end
  if type(p) == "table" then
    for k, v in pairs(p) do out[k] = v end
  end
  return out
end

local SAVE_VERSION = 1

---Where this room's world is saved: worlds/<name>/room.sav (a moon.fs save: checksummed, atomic,
---with the previous version kept as .bak).
function Host:save_path()
  return "worlds/" .. self.world_name .. "/room.sav"
end

---What a save holds: the world (players' entities left out: they travel in their records, since no
---seat owns them after a restart), the room state, the records, metadata and the content hash.
function Host:save_payload()
  local records = moon.pack.copy(self.records or {})
  local world = self.world and self.world:save() or nil
  if world then
    local seat_of = {}
    for _, p in pairs(self.players) do
      if p.entity then seat_of[p.entity] = p end
    end
    local keep = {}
    for _, d in ipairs(world.entities) do
      local p = seat_of[d.id]
      if not p then
        keep[#keep + 1] = d
      elseif p.identity and self.persist.keep_records then
        local r = records[p.identity] or {}
        r.entity, r.name, r.seen = d, p.name, M.wall_time()
        records[p.identity] = r
      end
    end
    world.entities = keep
  end
  local body = { world = world, state = self.state, records = records }
  return {
    v = SAVE_VERSION, kind = self.kind, name = self.world_name, seed = self.seed, created = self.created,
    saved = M.wall_time(), tick = self.tick, time = self.time, body = body, hash = moon.pack.hash(body),
  }
end

---Save the world now: in the background (persist.async), or at once with sync = true. Returns the
---content hash of what is being written.
function Host:save(sync)
  if not self.persist then return nil end
  local payload = self:save_payload()
  local bytes = moon.pack.deflate(moon.pack.encode(payload, { skip = true }), 3)
  local path = self:save_path()
  self.since_save = 0
  self.saves = self.saves + 1
  self.last_save_hash = payload.hash
  moon.sys.log("info", ("room %d: saving world '%s' #%d (%d bytes, hash %016x)"):format(self.id, self.world_name, self.saves, #bytes, payload.hash))
  if self.on_saving then self.on_saving(self, payload.hash) end
  if sync or not self.persist.async then
    local ok, err = moon.fs.write_save(path, bytes)
    if not ok then moon.sys.log("err", ("room %d: saving world '%s' failed: %s"):format(self.id, self.world_name, tostring(err))) end
    if self.on_saved then self.on_saved(self, payload.hash, ok) end
  else
    self.saving = true
    moon.fs.write_save_async(path, bytes, function(ok, err)
      self.saving = false
      if not ok then moon.sys.log("err", ("room %d: saving world '%s' failed: %s"):format(self.id, self.world_name, tostring(err))) end
      if self.on_saved then self.on_saved(self, payload.hash, ok) end
    end)
  end
  return payload.hash
end

---Load the saved world, if there is one. Returns false when there is no save; raises when the save
---cannot be read or fails verification (the room does not start on a damaged world).
function Host:load_save()
  local path = self:save_path()
  if not moon.fs.save_exists(path) then return false end
  local bytes, from_backup = moon.fs.read_save(path)
  if not bytes then error(("room: world save '%s' cannot be read: %s"):format(path, tostring(from_backup)), 0) end
  local ok, payload = pcall(function() return moon.pack.decode(moon.pack.inflate(bytes)) end)
  if not ok or type(payload) ~= "table" or type(payload.body) ~= "table" then
    error(("room: world save '%s' is damaged: %s"):format(path, tostring(ok and "no content" or payload)), 0)
  end
  if self.persist.verify and moon.pack.hash(payload.body) ~= payload.hash then
    error(("room: world save '%s' failed verification (content hash differs)"):format(path), 0)
  end
  local body = payload.body
  if body.world and self.world then self.world:load(body.world) end
  if body.state ~= nil then self.state = body.state end
  self.records = body.records or {}
  self.tick, self.time = payload.tick or 0, payload.time or 0
  self.seed, self.created = payload.seed, payload.created
  self.loaded_hash = payload.hash
  moon.sys.log("info", ("room %d: loaded world '%s' (hash %016x, tick %d%s)"):format(
    self.id, self.world_name, payload.hash, self.tick, from_backup == true and ", from the backup" or ""))
  if self.def.on_load_world then self.def.on_load_world(self, payload) end
  return true
end

---After an error the room keeps its last good save and writes worlds/<name>/crash-<time>.log.
function Host:write_crash_log(reason)
  if not self.persist then return end
  local name = ("worlds/%s/crash-%d.log"):format(self.world_name, M.wall_time())
  local text = ("room %d (%s), world '%s'\ntick %d, %d players online\nlast save hash %s\n\n%s\n"):format(
    self.id, self.kind, self.world_name, self.tick, self:count(),
    self.last_save_hash and ("%016x"):format(self.last_save_hash) or "none", tostring(reason))
  moon.fs.write_raw(name, text)
  moon.sys.log("err", ("room %d: crash log written to %s"):format(self.id, name))
end

---Seconds a dropped player's seat (and entity) is held for a reconnect: def.seat_grace, else 30 in
---persistent rooms, 60 in authoritative ones; rollback matches hold seats until the room ends.
function M.seat_grace(def, mode)
  if def.seat_grace then return def.seat_grace end
  if def.persist then return 30 end
  if (mode or def.mode) == "rollback" then return math.huge end
  return 60
end

---Players with a live connection.
function Host:count()
  local n = 0
  for _, p in pairs(self.players) do if p.state == "online" then n = n + 1 end end
  return n
end

---Seats in use: players online and those away (held for a reconnect).
function Host:taken()
  local n = 0
  for _ in pairs(self.players) do n = n + 1 end
  return n
end

function Host:full() return self:taken() >= self.max end

local function free_index(h)
  for i = 1, h.max do
    if not h.players[i] then return i end
  end
end

-- The seat this joining connection may take over: same token (any state), else same identity when
-- that seat is away, or online on a connection that has gone quiet (a client that restarted before
-- the server noticed the old connection drop; live clients ping every second).
local function held_seat(h, info)
  if info.token then
    for _, p in pairs(h.players) do
      if p.token == info.token then return p end
    end
  end
  if info.identity then
    for _, p in pairs(h.players) do
      if p.identity == info.identity then
        if p.state == "away" then return p end
        local st = moon.net.stats(p.conn)
        if not st or not st.open or (st.idle or 0) > 3 then return p end
      end
    end
  end
  return nil
end

---A connection joins (the lobby already said hello). info: { name, token, identity }.
---A player coming back (token, or identity: see held_seat) gets their seat and entity again; a
---connection still holding that seat is told { t = "kicked", reason = "replaced" } and closed.
function Host:join(conn, info)
  info = info or {}
  local p = held_seat(self, info)
  if p then
    if p.state == "online" and p.conn ~= conn then
      local old = p.conn
      self.by_conn[old] = nil
      M.unroute(old)
      moon.net.send(old, { t = "kicked", reason = "replaced" })
      moon.net.close(old)
      if self.on_player_left then self.on_player_left(self, { conn = old, index = p.index, token = p.token }, "replaced") end
    end
    local was_away = p.state == "away"
    p.conn, p.connected, p.state, p.away_since = conn, true, "online", nil
    p.name = info.name or p.name
    p.token = info.token or p.token
    p.identity = p.identity or info.identity
    -- inputs the old connection delivered are still applied; the client numbers on after p.ack
    self.by_conn[conn] = p
    M.route(conn, self)
    moon.net.send(conn, { t = "joined", room = self.id, index = p.index, mode = self.mode, code = self.code, resumed = true, ack = p.ack })
    if p.rep then p.rep:reset() end
    if was_away then
      self:broadcast({ t = "rejoined", index = p.index }, p)
      if self.on_seat_back then self.on_seat_back(self, p) end
    end
    if self.def.on_rejoin then self.def.on_rejoin(self, p) end
    return p
  end
  local index = free_index(self)
  if not index then
    moon.net.send(conn, { t = "reject", reason = "room full" })
    return nil
  end
  p = { conn = conn, index = index, name = info.name or ("player" .. index), token = info.token, identity = info.identity,
        connected = true, state = "online", inputs = {}, last_input = {}, ack = 0 }
  if self.replica then p.rep = self.replica:view({ budget = self.def.net_budget }) end
  self.players[index] = p
  self.by_conn[conn] = p
  M.route(conn, self)
  moon.net.send(conn, { t = "joined", room = self.id, index = index, mode = self.mode, code = self.code })
  -- a returning player of a persistent room gets their character back
  local record = self.persist and info.identity and self.records[info.identity]
  if self.world and record and record.entity then
    local e = self.world:unstash(record.entity)
    record.entity = nil
    if e then
      p.entity, e.owner = e.id, p.index
      if self.def.on_restore then self.def.on_restore(self, p, e, record) end
    end
  end
  if self.world and not p.entity and self.def.spawn_player then
    local e = self.def.spawn_player(self, p)
    p.entity = e and e.id
    if e then e.owner = p.index end
  end
  if self.def.on_join then self.def.on_join(self, p) end
  if self.mode == "rollback" and self:full() and not self.started then self:start_match() end
  return p
end

function Host:start_match()
  self.started = true
  local seed = self.def.seed or (moon.seed or 0)
  for _, p in pairs(self.players) do
    moon.net.send(p.conn, { t = "start", players = self.max, index = p.index, seed = seed })
  end
end

---A player's connection ended: their seat is held for seat_grace seconds (state "away"; others
---get { t = "away" }), then released. reason "bye" (the client left on purpose) releases at once.
function Host:leave(p, reason)
  if p.state ~= "online" then return end
  p.connected, p.state, p.away_since = false, "away", self.time
  self.by_conn[p.conn] = nil
  M.unroute(p.conn)
  if self.def.on_leave then self.def.on_leave(self, p, reason) end
  if self.on_player_left then self.on_player_left(self, p, reason) end
  if reason == "bye" or self.seat_grace <= 0 then
    self:release(p, reason)
  else
    self:broadcast({ t = "away", index = p.index })
    if self.on_seat_away then self.on_seat_away(self, p) end
  end
  if self:count() == 0 then
    if self.persist and self.persist.save_on_empty then self:save() end
    if self.on_empty then self.on_empty(self) end
  end
end

---Free a seat for good: def.on_release(room, p, reason) runs first (it may keep or store the
---player's entity, see 2A.4 records); otherwise the entity is removed. Everyone gets
---{ t = "left", index, reason }.
function Host:release(p, reason)
  if self.players[p.index] ~= p then return end
  if p.state == "online" then
    self.by_conn[p.conn] = nil
    M.unroute(p.conn)
    if self.on_player_left then self.on_player_left(self, p, reason) end
  end
  self.players[p.index] = nil
  p.state, p.connected = "released", false
  local keep = self.def.on_release and self.def.on_release(self, p, reason)
  -- persistent rooms keep the character in the player's record
  if not keep and self.persist and self.persist.keep_records and p.identity and p.entity and self.world then
    local e = self.world:get(p.entity)
    if e and not e._dead then
      local r = self.records[p.identity] or {}
      r.entity, r.name, r.seen = self.world:stash(e, "logout"), p.name, M.wall_time()
      self.records[p.identity] = r
      keep = true
    end
  end
  if not keep and not self.def.keep_entities and p.entity and self.world then
    local e = self.world:get(p.entity)
    if e then e:kill() end
  end
  self:broadcast({ t = "left", index = p.index, reason = reason })
  if self.on_seat_released then self.on_seat_released(self, p, reason) end
end

function Host:broadcast(msg, except)
  for _, p in pairs(self.players) do
    if p.connected and p ~= except then moon.net.send(p.conn, msg) end
  end
end

---Send a custom message to one player (or everyone with p = nil).
function Host:message(p, data)
  if p then moon.net.send(p.conn, { t = "msg", data = data }) else self:broadcast({ t = "msg", data = data }) end
end

---Listen server / tests: take a fresh connection directly (no lobby). The host answers its hello
---and puts it in the room when it asks to join.
function Host:accept(conn)
  self.pending = self.pending or {}
  self.pending[conn] = true
  M.route(conn, self)
end

function Host:on_event(ev)
  local p = self.by_conn[ev.conn]
  if not p and self.pending and self.pending[ev.conn] then
    if ev.type == "message" then
      local m = ev.data
      if m.t == "hello" then
        if m.v ~= M.PROTOCOL or m.schema ~= M.schema_hash() then
          moon.net.send(ev.conn, { t = "reject", reason = "version: please update the game" })
        else
          self.pending[ev.conn] = { name = m.name, token = m.token or moon.crypto.token(8), identity = M.identity_of(m) }
          M.agree(ev.conn, m.caps)
          moon.net.send(ev.conn, { t = "welcome", id = ev.conn, token = self.pending[ev.conn].token, caps = M.caps() })
        end
      elseif m.t == "join" and type(self.pending[ev.conn]) == "table" then
        local info = self.pending[ev.conn]
        self.pending[ev.conn] = nil
        self:join(ev.conn, info)
      end
    elseif ev.type == "close" then
      self.pending[ev.conn] = nil
    end
    return
  end
  if ev.type == "close" then
    if p then self:leave(p, ev.reason) end
    return
  end
  if ev.type ~= "message" or not p then return end
  local m = ev.data
  if m.t == "bye" then
    self:release(p, "bye")
  elseif m.t == "in" then
    p.inputs[#p.inputs + 1] = m
    if #p.inputs > 120 then table.remove(p.inputs, 1) end
  elseif m.t == "ri" then
    self:broadcast({ t = "ri", p = p.index, tick = m.tick, input = m.input }, p)
  elseif m.t == "hash" then
    -- every client reports the hash of the same confirmed ticks; the first report is the reference
    local seen = self.hashes[m.tick]
    if seen == nil then
      self.hashes[m.tick] = m.h
    elseif seen ~= m.h then
      self:broadcast({ t = "desync", tick = m.tick })
      moon.sys.log("warn", ("room %d: desync at tick %d"):format(self.id, m.tick))
    else
      self.hash_checks = (self.hash_checks or 0) + 1
      self:broadcast({ t = "synced", tick = m.tick })
    end
    self.hashes[m.tick - 600] = nil
  elseif m.t == "ping" then
    moon.net.send(p.conn, { t = "pong", time = m.time })
  elseif m.t == "msg" then
    if self.def.on_message then self.def.on_message(self, p, m.data) end
  elseif m.t == "rpc" then
    if not self:call_rpc(p, m.id, m.name, m.args) then
      moon.net.send(p.conn, { t = "rpc_refused", id = m.id, name = m.name })
    end
  end
end

---Area of interest for player p: room def `aoi = radius` sends only entities within that distance
---of the player's entity, `aoi = { w = 640, h = 360, margin = 64 }` those inside a rectangle around
---it, `aoi = function(room, p, view)` sets the view itself (view:focus / view:area). Prefabs with
---net_always = true, and the player's own entity, always go.
function Host:focus(p)
  local v, aoi = p.rep, self.def.aoi
  v:own(p.entity)
  if not aoi then return end
  if type(aoi) == "function" then return aoi(self, p, v) end
  local me = p.entity and self.world:get(p.entity)
  if not me then return v:focus() end
  if type(aoi) == "table" then
    local hw, hh = (aoi.w or 640) / 2, (aoi.h or 360) / 2
    v:area(me.x - hw, me.y - hh, me.x + hw, me.y + hh, aoi.margin or 32)
  else
    v:focus(me.x, me.y, aoi, aoi / 8)
  end
end

---Positions of the synced entities over the last second, for lag compensation (a ring of frames
---reused tick after tick: ids, xs, ys arrays and their length n).
function Host:record_history()
  local len = self.def.history or 60
  self.history = self.history or {}
  local frame = self.history[self.tick % len]
  if not frame then
    frame = { ids = {}, xs = {}, ys = {}, n = 0 }
    self.history[self.tick % len] = frame
  end
  local ids, xs, ys, n = frame.ids, frame.xs, frame.ys, 0
  for _, e in ipairs(self.world.entities) do
    if not e._dead then
      n = n + 1
      ids[n], xs[n], ys[n] = e.id, e.x, e.y
    end
  end
  for i = n + 1, frame.n do ids[i], xs[i], ys[i] = nil, nil, nil end
  frame.n, frame.tick = n, self.tick
end

---Lag compensation: run fn() with every other entity moved back to where player p saw it (the
---server tick its client was showing when it sent its latest input), then put them back.
---Hit checks for p's shots go inside: room:rewind(p, function() ... world:query_rect ... end).
function Host:rewind(p, fn)
  local len = self.def.history or 60
  local frame = p.view and self.history and self.history[p.view % len]
  if not frame or frame.tick ~= p.view then return fn() end
  local moved = {}
  local ids, xs, ys = frame.ids, frame.xs, frame.ys
  for i = 1, frame.n do
    local e = self.world:get(ids[i])
    local x, y = xs[i], ys[i]
    if e and not e._dead and e.id ~= p.entity and (e.x ~= x or e.y ~= y) then
      moved[#moved + 1] = { e, e.x, e.y }
      e.x, e.y = x, y
    end
  end
  local ok, a, b, c = pcall(fn)
  for _, m in ipairs(moved) do m[1].x, m[1].y = m[2], m[3] end
  if not ok then error(a, 0) end
  return a, b, c
end

---RPC from a client: prefab `rpc = { name = function(e, room, p, args) end }`. By default only the
---entity's owner (the player it was spawned for) may call; `rpc_public = { name = true }` opens one
---to everyone. Returns false when refused.
function Host:call_rpc(p, id, name, args)
  local e = self.world and self.world:get(id)
  if not e or type(name) ~= "string" then return false end
  local rpc = e.rpc
  local f = type(rpc) == "table" and rpc[name]
  if type(f) ~= "function" then return false end
  local public = type(e.rpc_public) == "table" and e.rpc_public[name]
  if not public and e.owner ~= p.index then return false end
  f(e, self, p, args)
  return true
end

---Advance the room one tick: inputs (one per player per tick), the world, snapshots.
function Host:update(dt)
  self.tick = self.tick + 1
  self.time = self.time + dt
  -- seats held for players who did not come back in time
  if self.seat_grace < math.huge then
    for _, p in pairs(self.players) do
      if p.state == "away" and self.time - p.away_since >= self.seat_grace then self:release(p, "timeout") end
    end
  end
  if self.persist then
    -- an empty persistent world waits for its players
    if self.persist.pause_when_empty and self:count() == 0 then return end
    self.since_save = self.since_save + dt
    local every = self.persist.autosave
    if every and every > 0 and self.since_save >= every and not self.saving then self:save() end
  end
  if self.world then
    -- every input a client sent is applied exactly once (its prediction replays the same ones);
    -- a tick without input moves nothing, and a backlog drains two per tick
    for _, p in pairs(self.players) do
      local e = p.entity and self.world:get(p.entity)
      local n = #p.inputs > 3 and 2 or 1
      for _ = 1, n do
        local m = table.remove(p.inputs, 1)
        if not m then break end
        p.last_input, p.ack = m.input, m.seq
        if m.view then p.view = m.view end
        if e and e.apply_input then
          e:apply_input(m.input, dt)
          if self.replica then self.replica:touch(e.id) end
        end
      end
    end
  end
  if self.def.on_tick then self.def.on_tick(self, dt) end
  if self.world then
    self.world:update(dt)
    self:record_history()
    if self.tick % self.send_every == 0 then
      M.replicate(self.replica, self.world)
      for _, p in pairs(self.players) do
        if p.connected and p.rep then
          self:focus(p)
          -- an acknowledgement alone is worth a message: the client's prediction drops those inputs
          local bytes = p.rep:snapshot({ t = "snap", tick = self.tick, ack = p.ack, you = p.entity }, p.ack ~= p.sent_ack)
          if bytes then
            moon.net.send_packed(p.conn, bytes)
            p.sent_ack = p.ack
          end
        end
      end
    end
  end
end

return M
