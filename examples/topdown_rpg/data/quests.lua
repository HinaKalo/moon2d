-- The elder's side quest (moon.kit.quests); the cat quest lives in the story variables instead.
return {
  field = {
    title_key = "field.title",
    ordered = true,
    objectives = {
      { kind = "kill", target = "slime", n = 3, text_key = "field.kill" },
      { kind = "talk", target = "elder", text_key = "field.report" },
    },
    rewards = { gold = 30, items = { potion = 2 } },
  },
}
