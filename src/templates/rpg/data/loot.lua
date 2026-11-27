-- Drop tables (moon.kit.loot): rolled with a seeded stream, so drops replay identically
return {
  slime = {
    always = { { item = "gel", n = 1 } },
    entries = {
      { item = "potion", weight = 2 },
      { item = "gold", n = { 1, 4 }, weight = 5 },
      { nothing = true, weight = 4 },
    },
  },
  chest = { always = { { item = "charm", n = 1 }, { item = "gold", n = 15 } } },
}
