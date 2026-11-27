-- The village: kits do the rules, this file wires the HUD and the bag screen.
local kit = moon.kit

return {
  title = "Village",
  world = true,
  level = "village",
  camera = { follow = "player", smooth = 10 },
  background = 0x25432bff,

  load = function(self)
    local st = moon.app.state
    st.quests = st.quests or kit.quests.new()
    st.ledger = st.ledger or kit.ledger.new()
    -- slime deaths in this world advance "kill slime" objectives
    kit.quests.watch(st.quests, self.world)
    moon.hud.banner("{{title}}", "talk to the elder (E)")
  end,

  update = function(self, dt)
    if moon.input.pressed("bag") then
      moon.input.consume("bag")
      moon.app.push("bag", { player = self.world:find("player") })
    end
  end,

  hud = function(self)
    local p = self.world:find("player")
    if not p then return end
    local hp, max = kit.stats.pool(p.stats, "hp")
    moon.hud.bar(6, 6, 60, 5, hp, max, { color = 0xe04040ff })
    moon.hud.text(("Gold %d"):format(moon.app.state.gold), "top-right")
    local left, _, frac = kit.abilities.remaining(p.abilities, "slash")
    moon.hud.cooldown(6, 14, 12, frac, { color = 0xf4f4f4ff })
    moon.hud.quests(moon.app.state.quests, 6, 32)
    moon.hud.minimap(self.level, self.world, 320 - 66, 18, 60, 20)
  end,
}
