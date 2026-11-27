-- A side-scrolling shoot 'em up: waves of enemies in patterns, power-ups, bombs, lives, score.
return {
  title = "{{title}}",
  identity = "{{identity}}",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  controls = {
    fire = { "z", "j", "space", "pad:a", "mouse:left" },
    bomb = { "x", "k", "pad:b", "mouse:right" },
    focus = { "shift", "pad:rb" },        -- slow movement for dodging
  },
  state = { score = 0, lives = 3, bombs = 2, power = 1 },
}
