-- Quests (moon.kit.quests): objectives advance on events; the elder hands out and pays this one
return {
  slimes = {
    title = "Slime trouble",
    ordered = true,
    objectives = {
      { kind = "kill", target = "slime", n = 3, text = "Defeat slimes" },
      { kind = "talk", target = "elder", text = "Report to the elder" },
    },
    rewards = { gold = 20, items = { sword = 1 } },
  },
}
