-- The conversations (moon.dialogue). Text comes from locale/*.json (text_key); conditions read the
-- story variables; hooks ("call") are in scenes/play.lua.
return {
  mira = { branch = {
    { cond = "quest == 'done'", next = "mira_after" },
    { cond = "quest == 'return'", next = "mira_reward" },
    { cond = "quest == 'cat'", next = "mira_waiting" },
    { next = "mira_hello" },
  } },
  mira_hello = { speaker = "Mira", text_key = "mira.hello", choices = {
    { text_key = "mira.accept", next = "mira_thanks", actions = { { "set", "quest", "cat" }, { "call", "rescue_start" } } },
    { text_key = "mira.decline" },
  } },
  mira_thanks = { speaker = "Mira", text_key = "mira.thanks" },
  mira_waiting = { speaker = "Mira", text_key = "mira.waiting" },
  mira_reward = { speaker = "Mira", text_key = "mira.reward",
    actions = { { "set", "quest", "done" }, { "tag", "has_lantern" }, { "call", "cat_home" } } },
  mira_after = { speaker = "Mira", text_key = "mira.after" },

  cat = { branch = { { cond = "quest == 'cat'", next = "cat_found" }, { next = "cat_idle" } } },
  cat_found = { speaker = "Cat", text_key = "cat.found", actions = { { "set", "quest", "return" }, { "call", "cat_follow" } } },
  cat_idle = { speaker = "Cat", text_key = "cat.idle" },

  -- the root node's action runs before its branch: talking counts for the side quest first
  elder = { actions = { { "call", "talked", "elder" } }, branch = {
    { cond = "watch == 'ready'", next = "elder_watch_done" },
    { cond = "watch == 'active'", next = "elder_watch_wait" },
    { cond = "quest == 'done' and watch == 'none'", next = "elder_watch" },
    { cond = "quest == 'done'", next = "elder_hero" },
    { cond = "night", next = "elder_night" },
    { next = "elder_hello" },
  } },
  elder_hello = { speaker = "Elder", text_key = "elder.hello" },
  elder_night = { speaker = "Elder", text_key = "elder.night" },
  elder_hero = { speaker = "Elder", text_key = "elder.hero" },
  elder_watch = { speaker = "Elder", text_key = "elder.watch", choices = {
    { text_key = "elder.watch_yes", next = "elder_watch_go", actions = { { "call", "watch_start" } } },
    { text_key = "elder.watch_no" },
  } },
  elder_watch_go = { speaker = "Elder", text_key = "elder.watch_go" },
  elder_watch_wait = { speaker = "Elder", text_key = "elder.watch_wait" },
  elder_watch_done = { speaker = "Elder", text_key = "elder.watch_done", actions = { { "call", "watch_reward" } } },
}
