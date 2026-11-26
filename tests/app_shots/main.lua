-- Screenshot helper for the built-in screens, mounted over an app game:
--   moon2d examples/starter --mount tests/app_shots --frames 50 --screenshot out/s.png -- play settings
-- args[1] is the scene to start in, args[2] a screen pushed on top after a few ticks.
moon.conf.app = true
for _, a in ipairs(moon.sys.args()) do
  if a == "zh" then moon.conf.lang = "zh" end -- built-in screens in Chinese
end
local t = 0
function moon.update()
  t = t + 1
  local args = moon.sys.args()
  if t == 8 and args[2] then
    if args[2] == "toast" then
      moon.hud.toast("Saved")
      moon.hud.log("coin +1")
    else
      moon.app.push(args[2], { mode = args[3] })
    end
  end
end
