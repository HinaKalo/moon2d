-- A top-down arena shooter: move, aim with the mouse (or the right stick), survive the waves.
return {
  title = "{{title}}",
  identity = "{{identity}}",
  width = 320, height = 180, scale = 4,
  start = "play",
  hires_text = true,
  controls = {
    fire = { "mouse:left", "space", "pad:rb", "axis:rt" },
    dash = { "shift", "mouse:right", "pad:lb" },
    aim_left = { "axis:rightx-" }, aim_right = { "axis:rightx+" },
    aim_up = { "axis:righty-" }, aim_down = { "axis:righty+" },
  },
  state = { score = 0 },
}
