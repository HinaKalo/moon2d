-- Drop tables (moon.kit.loot), rolled with rules.rng.
return {
  slime = {
    always = { { item = "gel", n = 1 } },
    entries = { { item = "potion", weight = 2 }, { item = "gold", n = { 2, 6 }, weight = 5 }, { nothing = true, weight = 3 } },
  },
}
