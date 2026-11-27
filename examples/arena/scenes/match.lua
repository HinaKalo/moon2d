-- A match. Local: both players' inputs feed sim.step every tick. Online: moon.netplay's rollback
-- runs sim.step with everyone's inputs, predicting the remote player and re-simulating when the
-- real input differs; the HUD shows ping and rollbacks.
local sim = require("sim")
local netplay = moon.netplay
local g = moon.gfx

return {
  background = 0x262b44ff,
  pausable = true,

  load = function(self, args)
    self.mode, self.bot = args.mode, args.bot
    if self.mode == "local" then
      self.world = moon.world.new()
      sim.setup(self.world, 2, moon.seed or 0)
    else
      self.session = netplay.connect(args.url, { name = moon.prefs.get("name", "player"), reconnect = false })
      self.session:use_rollback({ setup = sim.setup, step = sim.step, delay = 2 })
      self.session:join(args.join)
      self.session.on.joined = function(_, m)
        if m.code then moon.hud.toast("Room code " .. m.code, { life = 6 }) end
      end
      self.session.on.desync = function(_, tick) moon.hud.toast("desync at tick " .. tick) end
    end
  end,

  exit = function(self)
    if self.session then self.session:close() end
  end,

  current_world = function(self)
    if self.mode == "local" then return self.world end
    return self.session and self.session:rollback_world()
  end,

  update = function(self, dt)
    if self.mode == "local" then
      sim.step(self.world, { sim.read_input("p1"), sim.read_input("p2") }, dt)
    else
      netplay.pump()
      local s = self.session
      if s.state == "rejected" or s.state == "closed" then
        if not self.ended then
          self.ended = true
          moon.app.go("gameover", { title = "Disconnected", lines = { tostring(s.reason or s.state) } })
        end
        return
      end
      if s.rollback then s:send_input(self.bot and sim.bot_input(s:rollback_world(), s.index) or sim.read_input("p1")) end
      s:update(dt)
    end
    local w = self:current_world()
    local match = w and w:find("match")
    if match and match.winner > 0 and (match.over_t or 0) > 2 and not self.ended then
      self.ended = true
      local me = self.session and self.session.index
      local title = me and (match.winner == me and "You win!" or "You lose") or ("Player " .. match.winner .. " wins!")
      moon.app.go("victory", { title = title, lines = { ("KOs %d - %d"):format(match.kos[1] or 0, match.kos[2] or 0) } })
    end
  end,

  draw = function(self)
    g.set_color(0x333c57ff)
    g.rect("line", 2, 6, sim.W - 4, sim.H - 4)
    for x = 40, sim.W - 40, 40 do
      g.set_color(0x2b3050ff)
      g.line(x, 8, x, sim.H)
    end
    g.set_color("white")
    local w = self:current_world()
    if w then w:draw() end
  end,

  hud = function(self)
    local w = self:current_world()
    local match = w and w:find("match")
    if match then
      moon.hud.text(("P1 %d  -  %d P2"):format(match.kos[1] or 0, match.kos[2] or 0), "bottom", { margin = 3 })
    end
    local s = self.session
    if s then
      if not s.rollback then
        local what = s.state == "joined" and ("waiting for a rival" .. (s.code and ("  code " .. s.code) or "")) or (s.state .. "...")
        moon.hud.center(what, 80)
      else
        s:draw_stats("bottom-right")
      end
    end
  end,
}
