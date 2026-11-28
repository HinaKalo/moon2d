-- A headless bot client: joins a quick match, walks right for one second (60 inputs), then waits
-- until it sees both heroes where the server put them and its own prediction agrees. bot1 drops
-- its connection halfway and reconnects with its seat token. Errors fail the run.
local netplay = moon.netplay
local args = moon.sys.args()
local port = args[1] or "7791"
local name = args[2] or "bot"

local session
local ticks, joined_ticks, sent = 0, 0, 0
local greetings = 0
local first_index

function moon.load()
  require("moon.app").load() -- entities/ (the server loads the same folders: same schema hash)
  session = netplay.connect("ws://127.0.0.1:" .. port .. "/ws", { name = name })
  session.on.message = function(_, data)
    if data.kind == "hi" then greetings = greetings + 1 end
  end
  session:join({ mode = "quick" })
end

function moon.update(dt)
  ticks = ticks + 1
  netplay.pump()
  local st = session.state
  if st == "rejected" then error(name .. ": rejected: " .. tostring(session.reason)) end
  if st == "closed" and not session.retry_in then error(name .. ": closed: " .. tostring(session.reason)) end
  if ticks > 1400 then error(name .. ": timed out in state " .. st .. " after " .. joined_ticks .. " joined ticks") end
  if st ~= "joined" then
    session:update(dt) -- counts down the reconnect delay
    return
  end
  joined_ticks = joined_ticks + 1
  first_index = first_index or session.index
  if session.index ~= first_index then error(name .. ": came back on seat " .. session.index) end
  if joined_ticks == 1 then session:message({ kind = "hi" }) end
  -- bot1 loses its connection after 30 inputs (the server keeps its seat)
  if name == "bot1" and sent == 30 and (session.reconnects or 0) == 0 and not session.dropped then
    session.dropped = true
    moon.net.close(session.conn)
    session:on_event({ type = "close", conn = session.conn, reason = "test drop" })
    return
  end
  if sent < 60 then
    sent = sent + 1
    session:send_input({ x = 1 })
  else
    session:send_input({})
  end
  session:update(dt)
  local w = session.world
  if joined_ticks > 90 and w:count("hero") == 2 and greetings >= 1 then
    -- every hero took exactly its 60 steps (the own one once its moving inputs are acknowledged)
    local done = true
    for _, e in ipairs(w.entities) do
      if e.prefab == "hero" and e.steps ~= 60 then done = false end
    end
    local me = w:get(session.you)
    if done and me and math.abs(me.x - (20 * session.index + 60)) < 0.5 then
      if name == "bot1" and (session.reconnects or 0) ~= 1 then error("bot1 should have reconnected once") end
      moon.sys.log("info", ("%s: ok (index %d, x %.2f, %d ticks, %d reconnects)"):format(name, session.index, me.x, ticks, session.reconnects or 0))
      -- quit without a goodbye: the server holds this seat (and hero) for the other bot's check;
      -- session:close() would free it at once
      moon.sys.quit(0)
    end
  end
end
