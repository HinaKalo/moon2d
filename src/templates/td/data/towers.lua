-- Tower types in button order (fields go straight to moon.kit.td.build; no `id`, so the list keeps its order). upgrade: added per level, at upgrade_cost.
return {
  { kind = "arrow", name = "Arrow", cost = 30, color = 0x73eff7ff, range = 46, rate = 2.2, damage = 2, target = "first",
    upgrade = { damage = 1, range = 4 }, upgrade_cost = 25 },
  { kind = "cannon", name = "Cannon", cost = 60, color = 0xef7d57ff, range = 40, rate = 0.7, damage = 6, splash = 14, target = "strong",
    upgrade = { damage = 3, splash = 2 }, upgrade_cost = 45 },
  { kind = "frost", name = "Frost", cost = 45, color = 0xa7f070ff, range = 38, rate = 1.2, damage = 1, target = "close",
    slow = { factor = 0.45, time = 1.2 }, upgrade = { range = 6, damage = 1 }, upgrade_cost = 35 },
}
