-- The match simulation. Rollback needs it deterministic and plain data: everything lives in
-- entities (snapshotted by the world), inputs are small tables of held buttons, no wall clock and
-- no unseeded randomness. setup/step are what moon.netplay's rollback (and local play) call.
local M = {}

M.W, M.H = 320, 160          -- arena size (the HUD uses the strip below)
M.KOS_TO_WIN = 5
local SPAWNS = { { 60, 80 }, { 260, 80 }, { 160, 30 }, { 160, 130 } }
local COLORS = { 0x41a6f6ff, 0xb13e53ff, 0xa7f070ff, 0xffcd75ff }

---Read one player's input (the same shape goes over the network). prefix: "p1" / "p2".
function M.read_input(prefix)
  local x = moon.input.axis(prefix .. "_left", prefix .. "_right")
  local y = moon.input.axis(prefix .. "_up", prefix .. "_down")
  return {
    x = x > 0.3 and 1 or (x < -0.3 and -1 or 0), y = y > 0.3 and 1 or (y < -0.3 and -1 or 0),
    slash = moon.input.down(prefix .. "_slash") or nil, dash = moon.input.down(prefix .. "_dash") or nil,
  }
end

---A simple computer player (bots and tests): walk at the nearest rival, slash when close, dash
---now and then. Reads the world, returns an input like read_input.
function M.bot_input(world, me_index)
  local me, foe, best
  for _, d in ipairs(world:tagged("duelist")) do
    if d.player == me_index then me = d end
  end
  if not me then return {} end
  for _, d in ipairs(world:tagged("duelist")) do
    if d ~= me and d.down <= 0 then
      local dd = (d.x - me.x) ^ 2 + (d.y - me.y) ^ 2
      if not best or dd < best then foe, best = d, dd end
    end
  end
  if not foe then return {} end
  local dx, dy = foe.x - me.x, foe.y - me.y
  local tick = world.tick
  return {
    x = dx > 6 and 1 or (dx < -6 and -1 or 0), y = dy > 6 and 1 or (dy < -6 and -1 or 0),
    slash = (best < 20 * 20 and tick % 10 < 3) or nil,
    dash = (best > 70 * 70 and tick % 90 == me_index * 7) or nil,
  }
end

function M.setup(world, players, seed)
  world:spawn("match", { x = 0, y = 0, players = players, kos = {}, winner = 0, seed = seed or 0 })
  for p = 1, players do
    local s = SPAWNS[p]
    world:spawn("duelist", { x = s[1], y = s[2], player = p, color = COLORS[p], face_x = p == 1 and 1 or -1, face_y = 0 })
  end
end

local function respawn(d)
  local s = SPAWNS[d.player]
  d.x, d.y, d.hp, d.vx, d.vy, d.down = s[1], s[2], 3, 0, 0, 0
  d.invuln = 1.0
end

function M.step(world, inputs, dt)
  local match = world:find("match")
  if match.winner > 0 then
    match.over_t = (match.over_t or 0) + dt
    return world:update(dt)
  end
  local duelists = world:tagged("duelist")
  for _, d in ipairs(duelists) do
    local inp = inputs[d.player] or {}
    d.cd = math.max(0, d.cd - dt)
    d.dash_cd = math.max(0, d.dash_cd - dt)
    d.slash_t = math.max(0, d.slash_t - dt)
    d.invuln = math.max(0, d.invuln - dt)
    if d.down > 0 then
      d.down = d.down - dt
      if d.down <= 0 then respawn(d) end
    else
      local ix, iy = inp.x or 0, inp.y or 0
      if ix ~= 0 or iy ~= 0 then d.face_x, d.face_y = ix, iy end
      -- edges: pressed this tick, held the last
      local slash, dash = inp.slash == true, inp.dash == true
      if slash and not d.held_slash and d.cd <= 0 then
        d.cd, d.slash_t, d.hit_done = 0.35, 0.12, false
      end
      if dash and not d.held_dash and d.dash_cd <= 0 then
        local n = math.sqrt(d.face_x * d.face_x + d.face_y * d.face_y)
        d.vx, d.vy = d.face_x / n * 260, d.face_y / n * 260
        d.dash_cd, d.invuln = 0.9, math.max(d.invuln, 0.15)
      end
      d.held_slash, d.held_dash = slash, dash
      local speed = d.slash_t > 0 and 30 or 80
      local n = (ix ~= 0 and iy ~= 0) and 0.7071 or 1
      d.x = d.x + (ix * speed * n + d.vx) * dt
      d.y = d.y + (iy * speed * n + d.vy) * dt
      d.vx, d.vy = d.vx * (1 - math.min(1, 8 * dt)), d.vy * (1 - math.min(1, 8 * dt))
      d.x = math.max(8, math.min(M.W - 8, d.x))
      d.y = math.max(12, math.min(M.H - 4, d.y))
    end
  end
  -- slashes: an arc in front of the attacker, once per swing
  for _, a in ipairs(duelists) do
    if a.slash_t > 0 and not a.hit_done and a.down <= 0 then
      local n = math.sqrt(a.face_x * a.face_x + a.face_y * a.face_y)
      local cx, cy = a.x + a.face_x / n * 12, a.y - 6 + a.face_y / n * 12
      for _, t in ipairs(duelists) do
        if t ~= a and t.down <= 0 and t.invuln <= 0 then
          local dx, dy = t.x - cx, t.y - 6 - cy
          if dx * dx + dy * dy < 14 * 14 then
            a.hit_done = true
            t.hp = t.hp - 1
            t.vx, t.vy = a.face_x / n * 220, a.face_y / n * 220
            t.flash, t.invuln = 0.15, 0.3
            if t.hp <= 0 then
              t.down = 1.5
              match.kos[a.player] = (match.kos[a.player] or 0) + 1
              if match.kos[a.player] >= M.KOS_TO_WIN then match.winner = a.player end
            end
          end
        end
      end
    end
  end
  world:update(dt)
end

return M
