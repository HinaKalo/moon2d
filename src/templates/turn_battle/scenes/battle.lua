-- The battle. The rules live in moon.kit.turns; this scene picks commands (menus for the party,
-- a simple AI for monsters), animates hits and shows the log.
local kit = moon.kit
local turns, stats = kit.turns, kit.stats
local g, ui = moon.gfx, moon.ui

-- skills as a turns command: { kind = "skill", skill = "fire", target = "Slime" }
turns.commands.skill = function(b, actor, cmd)
  local sk = moon.app.data.skills[cmd.skill]
  local target = turns.actor(b, cmd.target)
  stats.change(actor.stats, "mp", -sk.mp)
  b.log[#b.log + 1] = actor.id .. " casts " .. sk.name
  if sk.heal then
    stats.change(target.stats, "hp", sk.heal)
    b.log[#b.log + 1] = target.id .. " recovers " .. sk.heal
    return { kind = "skill", target = target.id, heal = sk.heal }
  end
  return { kind = "skill", target = target.id, hit = turns.hit(b, actor, target, sk.spec) }
end

local function make_actor(row, side)
  local s = stats.new(row.stats, { hp = "max_hp", mp = row.stats.max_mp and "max_mp" or nil })
  return { id = row.name, side = side, stats = s, color = row.color, weak = row.weak, skills = row.skills or {} }
end

return {
  background = 0x29366fff,
  pausable = true,

  load = function(self)
    local actors = {}
    for _, row in ipairs(moon.app.data.party) do actors[#actors + 1] = make_actor(row, "party") end
    for _, row in ipairs(moon.app.data.enemies) do actors[#actors + 1] = make_actor(row, "enemy") end
    self.battle = turns.new({
      actors = actors,
      modules = { turns.modules.one_more, turns.modules.weakness },
      rng = moon.rng.new((moon.seed or 0) + 5),
    })
    self.menu = "command"   -- command | skill | target
    self.wait = 0.6         -- pause between actions so they can be read
    self.shake = {}         -- actor id -> seconds of shaking after a hit
    self.pos = {}
    local px, ex = 0, 0
    for _, a in ipairs(actors) do
      if a.side == "party" then
        px = px + 1
        self.pos[a.id] = { 228 + px * 28, 48 + px * 32 }
      else
        ex = ex + 1
        self.pos[a.id] = { 40 + (ex % 2) * 30, 30 + ex * 28 }
      end
    end
  end,

  act = function(self, cmd)
    local result = turns.act(self.battle, cmd)
    if result and result.target then
      self.shake[result.target] = 0.3
      local p = self.pos[result.target]
      if result.hit then
        moon.feel.popup(tostring(result.hit.amount), p[1], p[2] - 18, { color = result.hit.crit and 0xffcd75ff or 0xf4f4f4ff })
      elseif result.heal then
        moon.feel.popup("+" .. result.heal, p[1], p[2] - 18, { color = 0xa7f070ff })
      end
    end
    self.menu, self.choice, self.wait = "command", nil, 0.7
  end,

  update = function(self, dt)
    for id, t in pairs(self.shake) do self.shake[id] = t > dt and t - dt or nil end
    local winner = turns.over(self.battle)
    if winner and not self.ended then
      self.ended = true
      if winner == "party" then
        moon.app.go("victory", { lines = { "The monsters flee!", "Rounds: " .. self.battle.round } })
      else
        moon.app.go("gameover", { lines = { "The party has fallen." } })
      end
      return
    end
    if self.wait > 0 then
      self.wait = self.wait - dt
      return
    end
    local actor = turns.current(self.battle)
    if actor and actor.side == "enemy" then
      -- monsters: attack the party member with the least hp
      local foes = turns.side(self.battle, "party")
      table.sort(foes, function(a, b) return stats.pool(a.stats, "hp") < stats.pool(b.stats, "hp") end)
      if foes[1] then self:act({ kind = "attack", target = foes[1].id, spec = { power = 1, variance = 0.2, crit = 0.05 } }) end
    end
  end,

  draw = function(self)
    for _, a in ipairs(self.battle.actors) do
      local p = self.pos[a.id]
      local alive = turns.alive(a)
      local dx = self.shake[a.id] and math.sin(self.shake[a.id] * 60) * 2 or 0
      local current = turns.current(self.battle) == a and self.wait <= 0
      g.set_color(alive and a.color or 0x333c57ff)
      if a.side == "party" then
        g.rect("fill", p[1] - 6 + dx, p[2] - 16, 12, 16)
        g.circle("fill", p[1] + dx, p[2] - 20, 5)
      else
        g.ellipse("fill", p[1] + dx, p[2] - 7, a.id == "Golem" and 11 or 8, a.id == "Golem" and 10 or 7)
      end
      if current then
        g.set_color(0xffcd75ff)
        g.polygon("fill", { p[1] - 3, p[2] - 32, p[1] + 3, p[2] - 32, p[1], p[2] - 28 })
      end
      if alive then
        local hp, max = stats.pool(a.stats, "hp")
        moon.hud.bar(p[1] - 10, p[2] + 3, 20, 2, hp, max, { color = 0xe04040ff })
      end
    end
    g.set_color("white")
  end,

  ui = function(self)
    local b = self.battle
    -- party status
    ui.begin()
    ui.panel(168, 128, 148, 48)
    for _, a in ipairs(b.actors) do
      if a.side == "party" then
        local hp, mhp = stats.pool(a.stats, "hp")
        local mp = stats.pool(a.stats, "mp")
        ui.label(("%s %d/%d MP %d"):format(a.id, hp, mhp, mp or 0))
      end
    end
    ui.end_panel()
    -- log
    ui.panel(4, 128, 160, 48)
    for i = math.max(1, #b.log - 2), #b.log do ui.label(b.log[i]) end
    ui.end_panel()
    -- command menus for the party
    local actor = turns.current(b)
    if actor and actor.side == "party" and self.wait <= 0 and not self.ended then
      ui.panel(112, 6, 92, 0)
      ui.label(actor.id .. "'s turn")
      if self.menu == "command" then
        if ui.button("Attack") then self.menu, self.choice = "target", { kind = "attack", spec = { power = 2, variance = 0.15 }, side = "enemy" } end
        if #actor.skills > 0 and ui.button("Skills") then self.menu = "skill" end
        if ui.button("Defend") then self:act({ kind = "defend" }) end
      elseif self.menu == "skill" then
        for _, id in ipairs(actor.skills) do
          local sk = moon.app.data.skills[id]
          local mp = stats.pool(actor.stats, "mp") or 0
          if ui.button(("%s (%d MP)"):format(sk.name, sk.mp), { disabled = mp < sk.mp }) and mp >= sk.mp then
            self.menu, self.choice = "target", { kind = "skill", skill = id, side = sk.target == "ally" and "party" or "enemy" }
          end
        end
        if ui.button("Back") or ui.back() then self.menu = "command" end
      elseif self.menu == "target" then
        for _, t in ipairs(turns.side(b, self.choice.side)) do
          if ui.button(t.id, { id = "target_" .. t.id }) then
            local cmd = self.choice
            cmd.target, cmd.side = t.id, nil
            self:act(cmd)
            break
          end
        end
        if self.menu == "target" and (ui.button("Back") or ui.back()) then self.menu = "command" end
      end
      ui.end_panel()
    end
    ui.finish()
  end,
}
