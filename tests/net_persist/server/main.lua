-- The lobby ends the server once the world room reports its check (exit 1 when it failed).
return {
  on_room = function(_, d)
    if d.t == "check" then moon.sys.quit(d.ok and 0 or 1) end
  end,
}
