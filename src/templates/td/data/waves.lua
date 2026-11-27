-- Waves: groups of creeps (count, seconds between them, stats). Space starts the next wave.
return {
  { { n = 8, every = 0.9, hp = 6, speed = 26, reward = 4 } },
  { { n = 12, every = 0.7, hp = 9, speed = 28, reward = 4 } },
  { { n = 6, every = 1.2, hp = 30, speed = 18, reward = 10, kind = "brute" }, { n = 10, every = 0.5, hp = 8, speed = 36, reward = 3 } },
  { { n = 20, every = 0.35, hp = 12, speed = 34, reward = 3 } },
  { { n = 3, every = 3, hp = 140, speed = 14, reward = 40, kind = "brute" }, { n = 16, every = 0.4, hp = 14, speed = 32, reward = 3 } },
}
