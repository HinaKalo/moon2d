-- The script: a moon.dialogue graph. Custom fields drive the stage (scenes/story.lua):
--   bg = "platform" | "train" | "dawn"     show = { who, side } or false     ending = "name"
-- Choices change variables (trust); branches pick the ending.
return {
  start = { bg = "platform", show = false, text = "11:58 PM. The last train is late, and the platform is empty.", next = "s2" },
  s2 = { text = "Almost empty. Someone is sitting on the bench under the broken lamp.", next = "s3" },
  s3 = { show = { "mira", "right" }, speaker = "Mira", text = "You're waiting for the 12:04 too? It's been late every night this week.", next = "c1" },
  c1 = { speaker = "Mira", text = "Sorry. I talk when I'm nervous.", choices = {
    { text = "\"Nervous about what?\"", next = "nervous", actions = { { "inc", "trust", 1 } } },
    { text = "Put your headphones on.", next = "quiet" },
  } },
  nervous = { speaker = "Mira", text = "Tomorrow I start a job in a city where I don't know anyone. Silly, right?", next = "c2" },
  quiet = { show = false, text = "The music doesn't quite cover the sound of her humming the same four notes, over and over.", next = "quiet2" },
  quiet2 = { show = { "mira", "right" }, speaker = "Mira", text = "...You can hear me humming, can't you. Sorry.", next = "c2" },
  c2 = { speaker = "Mira", text = "Where are you headed?", choices = {
    { text = "\"Home. First time in three years.\"", next = "home", actions = { { "inc", "trust", 1 } } },
    { text = "\"Wherever the train goes.\"", next = "anywhere" },
  } },
  home = { speaker = "Mira", text = "Three years! Will they recognize you?", next = "train" },
  anywhere = { speaker = "Mira", text = "That sounds either very brave or very sad.", next = "train" },
  train = { bg = "train", show = false, text = "Headlights. The train finally pulls in, almost empty, humming like her song.", next = "t2" },
  t2 = { show = { "mira", "left" }, speaker = "Mira", text = "Mind if I sit here? Empty trains feel haunted.", next = "c3" },
  c3 = { speaker = "Mira", text = "My stop is the last one. Yours?", choices = {
    { text = "\"Mine too.\"", next = "same", actions = { { "inc", "trust", 1 } } },
    { text = "\"Two before yours.\"", next = "branch" },
    { text = "\"Tell me about the job.\"", next = "job", cond = "trust >= 1" },
  } },
  job = { speaker = "Mira", text = "Lighthouse keeper's assistant. Nobody believes me. There are still four of them on this coast.", next = "job2", actions = { { "inc", "trust", 1 } } },
  job2 = { speaker = "Mira", text = "The four notes I keep humming? It's the fog signal. I practiced.", next = "branch" },
  same = { speaker = "Mira", text = "Then I'll have someone to wake me up. Deal?", next = "branch" },
  branch = { branch = { { cond = "trust >= 3", next = "good1" }, { next = "plain1" } } },
  good1 = { bg = "dawn", show = { "mira", "left" }, speaker = "Mira", text = "Look, the sea. I've never seen it before. Thank you for talking with me.", next = "good2" },
  good2 = { speaker = "Mira", text = "If you're ever near the lighthouse, listen for four notes in the fog.", next = "end_good" },
  end_good = { show = false, ending = "Four Notes in the Fog", text = "You do visit, one spring. You hear the notes long before you see the light." },
  plain1 = { bg = "dawn", show = false, text = "You doze off. When you wake, the seat beside you is empty.", next = "plain2" },
  plain2 = { text = "On the window, written in the fog of breath: four little notes, and a smiley face.", next = "end_plain" },
  end_plain = { ending = "Strangers on the Last Train", text = "You never learn her name. Some nights, you still hum the tune." },
}
