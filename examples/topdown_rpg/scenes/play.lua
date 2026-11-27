-- The village at dusk. The prefabs walk, fight and loot on their own; this scene adds the story
-- (moon.story + moon.dialogue), day and night (moon.fx.lights), quests and the HUD, and reports
-- milestones to moon.online when online features are on.
local kit = moon.kit
local L = moon.locale
local g = moon.gfx

local function online_on()
  local o = moon.conf.online or {}
  if o.enabled then return true end
  for _, a in ipairs(moon.sys.args()) do if a == "online" then return true end end
  return false
end

return {
  world = true,
  level = "village",
  camera = { follow = "player", smooth = 6 },
  state = { time = 0.55, clock = 0 },     -- saved with the game (pause menu > Save)

  load = function(self)
    local st = moon.app.state
    st.quests = st.quests or kit.quests.new()
    kit.quests.watch(st.quests, self.world)

    -- the story: variables the dialogue reads and changes (kept in the scene state for saves)
    self.story = moon.story.new()
    if self.state.story then
      self.story:deserialize(self.state.story)
    else
      self.story:set("quest", "none")
      self.story:set("watch", "none")
    end
    self.runner = moon.dialogue.new(moon.app.data.dialogue, {
      story = self.story, vars = { name = "Ash" },
      hooks = {
        rescue_start = function() self.state.rescue_t0 = self.state.clock end,
        cat_follow = function()
          self.world:find("cat").following = true
          if self.online then moon.online.unlock("cat_found") end
        end,
        cat_home = function() self:cat_home() end,
        talked = function(npc)
          kit.quests.notify(st.quests, "talk", npc)
          if kit.quests.status(st.quests, "field") == "ready" then self.story:set("watch", "ready") end
        end,
        watch_start = function()
          kit.quests.start(st.quests, "field")
          self.story:set("watch", "active")
          moon.hud.banner(L.t("field.title"), L.t("field.kill"))
        end,
        watch_reward = function()
          kit.quests.complete(st.quests, "field", function(r)
            st.gold = st.gold + r.gold
            local p = self.world:find("player")
            for item, n in pairs(r.items) do kit.inventory.add(p.inventory, item, n) end
          end)
          self.story:set("watch", "done")
        end,
      },
    })
    self.box = moon.dialogue.box(self.runner, { h = 52, cps = 45 })
    self.story:set("night", self.state.time > 0.6 or self.state.time < 0.15)

    -- lights: one per lantern, plus yours once Mira gives you a lantern
    self.lights = moon.fx.lights({ ambient = 0x101830ff })
    self.lanterns = {}
    for i, e in ipairs(self.world:tagged("lantern")) do
      self.lanterns[i] = { e = e, id = self.lights:add({ x = e.x, y = e.y - 14, radius = 70, color = 0xffcd75ff }) }
    end
    self.walls = {}
    for _, b in ipairs(self.level.blocks) do
      if b.ch == "#" then self.walls[#self.walls + 1] = b end
    end

    self.online = online_on()
    if self.online then
      moon.online.setup()
      moon.online.ensure_login(function() moon.online.fetch_config() end)
    end
    if not self.state.story then moon.hud.banner("Lantern Village", L.t("ui.hint")) end
  end,

  talking = function(self) return not self.runner.done end,

  cat_home = function(self)
    local cat, mira, p = self.world:find("cat"), self.world:find("mira"), self.world:find("player")
    cat.following = false
    cat:set_pos(mira.x + 14, mira.y + 2)
    kit.inventory.add(p.inventory, "lantern", 1)
    moon.hud.toast(L.t("ui.lantern"))
    local secs = math.floor((self.state.clock - (self.state.rescue_t0 or 0)) * 10) / 10
    moon.hud.log(L.t("ui.rescue_time", { t = secs }))
    moon.app.autosave()
    if self.online then
      moon.online.unlock("village_hero")
      moon.online.submit_score("rescue", secs)
      moon.online.track("rescue", { seconds = secs })
      local data = moon.fs.read_save("autosave")
      if data then
        moon.online.save("autosave", data, function(ok) if ok then moon.hud.toast(L.t("ui.saved_cloud")) end end)
      end
    end
  end,

  update = function(self, dt)
    local st = self.state
    st.clock = st.clock + dt
    -- one day every two minutes
    st.time = (st.time + dt / 120) % 1
    local night = st.time > 0.6 or st.time < 0.15
    if night ~= self.story:get("night") then
      self.story:set("night", night)
      moon.hud.toast(L.t(night and "ui.night" or "ui.day"))
    end
    for _, s in ipairs(self.world:tagged("slime")) do s.hidden = not night end

    -- talk: the nearest villager in reach
    local p = self.world:find("player")
    self.near = nil
    if p and self.runner.done then
      for _, n in ipairs(self.world:tagged("npc")) do
        if p:distance(n) < 22 then self.near = n end
      end
      if self.near and moon.input.pressed("interact") then
        moon.input.consume("interact")
        self.runner:start(self.near.node)
      end
    end
    if not self.runner.done then self.box:update(dt) end
    st.story = self.story:serialize()

    -- lanterns flicker and burn at night; you carry one after the rescue
    for i, l in ipairs(self.lanterns) do
      self.lights:set(l.id, { intensity = 0.9 + moon.rng.noise(st.clock * 3, i) * 0.25 })
    end
    if p and kit.inventory.count(p.inventory, "lantern") > 0 then
      self.my_light = self.my_light or self.lights:add({ radius = 60, color = 0xffe0a0ff, intensity = 0.9 })
      self.lights:set(self.my_light, { x = p.x, y = p.y - 8 })
    end
  end,

  draw_back = function(self)
    -- grass pattern and water ripples under everything
    local cam = self.camera
    local v = cam:visible(16)
    for y = math.max(0, math.floor(v.y / 16)), math.floor((v.y + v.h) / 16) do
      for x = math.max(0, math.floor(v.x / 16)), math.floor((v.x + v.w) / 16) do
        if (x * 7 + y * 13) % 5 == 0 and self.level:cell(x * 16, y * 16) == 0 then
          g.set_color(0x2f8a5cff)
          g.rect("fill", x * 16, y * 16, 16, 16)
        end
      end
    end
    g.set_color(0x41a6f6ff)
    for _, b in ipairs(self.level.blocks) do
      if b.ch == "~" then
        local w = math.sin(self.state.clock * 2 + b.x + b.y) * 3
        g.line(b.x + 3 + w, b.y + 6, b.x + 9 + w, b.y + 6)
      end
    end
    g.set_color("white")
  end,

  hud = function(self)
    -- night: darkness with light from the lanterns, walls casting shadows
    local k = (math.cos((self.state.time - 0.25) * math.pi * 2) + 1) / 2   -- 1 at noon
    if k < 0.98 then
      local u = moon.util
      self.lights:set_ambient(g.rgba(u.lerp(0.08, 1, k), u.lerp(0.10, 1, k), u.lerp(0.22, 1, k), 1))
      self.lights:clear_occluders()
      for _, b in ipairs(self.walls) do self.lights:occluder(b.x, b.y, 16, 16) end
      for _, l in ipairs(self.lanterns) do self.lights:set(l.id, { on = k < 0.75 }) end
      self.lights:draw(self.camera:view())
    end

    local p = self.world:find("player")
    if p then
      local hp, max = kit.stats.pool(p.stats, "hp")
      moon.hud.bar(4, 4, 60, 5, hp, max, { color = 0xe04040ff })
      moon.hud.text(L.t("ui.gold", { n = moon.app.state.gold }) .. ("   x%d"):format(kit.inventory.count(p.inventory, "potion")), "top-right")
    end
    local q = self.story:get("quest")
    g.set_color(q == "done" and 0xa7f070ff or 0xf4f4f4ff)
    g.print(L.t("quest." .. q), 4, 12)
    g.set_color("white")
    moon.hud.quests(moon.app.state.quests, 4, 24)
    if self.near and self.runner.done then
      local sx, sy = self.camera:to_screen(self.near.x, self.near.y - 22)
      g.set_color(0xffcd75ff)
      g.print("!", sx - 2, sy + math.sin(self.state.clock * 6) * 1.5)
      g.set_color("white")
    end
  end,

  ui = function(self)
    if not self.runner.done then self.box:draw() end
  end,
}
