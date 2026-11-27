-- The heroes, in order (no `id` field: data tables with ids are keyed by them). Stats go to moon.kit.stats.new; pools hp/mp fill from max_hp/max_mp).
return {
  { name = "Knight", color = 0x41a6f6ff, stats = { atk = 9, def = 6, speed = 4, max_hp = 60, max_mp = 6, crit = 0.05 }, skills = { "guard_break" } },
  { name = "Mage", color = 0xb13e53ff, stats = { atk = 4, def = 2, speed = 7, max_hp = 34, max_mp = 20, crit = 0.1 }, skills = { "fire", "heal" } },
}
