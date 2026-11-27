-- Co-op in the east field: a moon.netplay session mirrors the server room's world; your hero is
-- predicted locally. Start the server with `moon2d serve examples/topdown_rpg`.
local netplay = moon.netplay
local L = moon.locale
local g = moon.gfx

local function ws_url()
  local http = (moon.conf.online or {}).url or "http://127.0.0.1:7777"
  return http:gsub("^http", "ws") .. "/ws"
end

-- the bot used by tests: walk at the nearest slime and swing
local function bot_input(world, me)
  local hero = me and world:get(me)
  local slime = hero and world:near(hero.x, hero.y, 400, "slime")[1]
  if not slime then return {} end
  local dx, dy = slime.x - hero.x, slime.y - hero.y
  return { x = dx > 8 and 1 or (dx < -8 and -1 or 0), y = dy > 4 and 1 or (dy < -4 and -1 or 0),
    attack = (dx * dx + dy * dy < 22 * 22 and world.tick % 12 < 2) or nil }
end

return {
  background = 0x2f8a5cff,
  camera = { smooth = 6 },
  pausable = false,

  load = function(self, args)
    args = args or {}
    self.bot = args.bot
    self.session = netplay.connect(args.url or ws_url(), { name = args.name or "hero" })
    self.level = moon.level.load(self.session.world, "field", { skip_entities = true })
    self.camera:set_bounds(0, 0, self.level.width, self.level.height)
    self.session:join({ mode = "quick" })
    self.wave, self.cleared = 1, 0
    self.session.on.message = function(_, data)
      if data.kind == "wave" then
        self.wave, self.cleared = data.wave, data.cleared
        if data.wave > 1 then moon.hud.banner("Wave " .. data.wave) end
      end
    end
  end,

  exit = function(self) self.session:close() end,

  update = function(self, dt)
    netplay.pump()
    local s = self.session
    if s.state == "rejected" or (s.state == "closed" and not s.retry_in) then
      if not self.left then
        self.left = true
        moon.app.go("gameover", { title = "Disconnected", lines = { tostring(s.reason or s.state) } })
      end
      return
    end
    if moon.input.pressed("pause") then
      self.left = true
      return moon.app.go_title()
    end
    if s.state == "joined" then
      local input
      if self.bot then
        input = bot_input(s.world, s.you)
      else
        local x, y = moon.input.vector("left", "right", "up", "down")
        input = { x = x > 0.3 and 1 or (x < -0.3 and -1 or 0), y = y > 0.3 and 1 or (y < -0.3 and -1 or 0),
          attack = moon.input.down("attack") or nil }
      end
      s:send_input(input)
    end
    s:update(dt)
    local me = s.you and s.world:get(s.you)
    if me then self.camera:follow(me.x, me.y) end
  end,

  draw = function(self)
    self.level:draw(self.camera)
    self.session.world:draw()
  end,

  hud = function(self)
    local s = self.session
    local me = s.you and s.world:get(s.you)
    if me then moon.hud.bar(4, 4, 60, 5, me.hp, me.max_hp, { color = 0xe04040ff }) end
    moon.hud.text(L.t("ui.coop_score", { n = self.cleared }), "top-right")
    if s.state ~= "joined" or s.world:count("hero") < 2 then
      moon.hud.center(L.t("ui.coop_wait", { code = s.room or "..." }), 70)
    end
    moon.hud.text(L.t("ui.coop_hint"), "bottom", { color = 0x94b0c2ff })
    s:draw_stats("top-right", { dy = 11 })
  end,
}
