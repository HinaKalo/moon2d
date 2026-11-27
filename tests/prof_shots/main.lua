-- Screenshot helper: turns the profiler on (mounted over an app game).
moon.conf.app = true
local t = 0
function moon.update()
  t = t + 1
  if t == 2 then require("moon.prof").enable(true) end
end
