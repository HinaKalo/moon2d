-- Items by id (moon.kit.inventory, equipment and shop read these)
return {
  { id = "gel", name = "Slime gel", desc = "Sticky. Worth a little.", value = 2 },
  { id = "potion", name = "Potion", desc = "Restores 15 HP (Q).", value = 8, max_stack = 9, heal = 15 },
  { id = "sword", name = "Iron sword", desc = "+4 attack", slot = "weapon", stats = { atk = 4 }, value = 30 },
  { id = "charm", name = "Swift charm", desc = "+20% speed", slot = "charm", mul = { speed = 0.2 }, value = 25 },
}
