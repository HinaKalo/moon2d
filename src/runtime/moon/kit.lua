-- moon.kit — gameplay kits. Each one works on plain tables (so its state can live in an entity
-- component, be saved, copied and sent over the network) and reads content from data tables
-- (moon.data, filled by moon.app from data/*.lua) when ids are used.
--
--   moon.kit.stats       base stats + modifiers (add, then multiply, then override) + pools
--   moon.kit.status      buffs/debuffs: duration, stacks, periodic ticks, stat modifiers
--   moon.kit.combat      damage formula: defense, resistances, crits, elements
--   moon.kit.abilities   cooldowns, costs, charges, targeting checks
--   moon.kit.inventory   stacks and slots;  moon.kit.equipment  slots that add stat modifiers
--   moon.kit.wallet      currencies;  moon.kit.shop  stock, prices, conditions;  moon.kit.crafting
--   moon.kit.loot        weighted, nested drop tables with rarity (seeded rng streams)
--   moon.kit.ledger      rewards granted once per id
--   moon.kit.quests      objectives driven by events, rewards, a journal
--   moon.kit.waves       data-driven spawn waves for a moon.world
--   moon.kit.ai          behavior-tree presets (patrol, chase, attack with tokens, flee, keep away)
--   moon.kit.progress    XP/levels, achievements, play statistics
--   moon.kit.checkpoint  respawn points and autosave
--   moon.kit.dice, moon.kit.cards, moon.kit.turns, moon.kit.td, moon.kit.tactics  genre kits

return setmetatable({}, {
  __index = function(t, k)
    local ok, mod = pcall(require, "moon.kit." .. k)
    if not ok then
      if tostring(mod):find("module 'moon.kit." .. k .. "' not found", 1, true) then return nil end
      error(mod, 2)
    end
    rawset(t, k, mod)
    return mod
  end,
})
