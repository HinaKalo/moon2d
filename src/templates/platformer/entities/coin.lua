return {
  tags = { "pickup" },
  shape = { r = 4, color = 0xffe066ff },
  body = { w = 8, h = 8, kind = "trigger" },
  on_enter = function(e, who)
    if who:is("player") then
      moon.app.state.coins = moon.app.state.coins + 1
      moon.hud.log("coin +1")
      e:kill()
    end
  end,
}
