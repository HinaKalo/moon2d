-- Shared by the server (authoritative) and the clients (prediction of their own hero).
return {
  speed = 60,
  sync = { "x", "y", "steps" },
  steps = 0,
  apply_input = function(e, input, dt)
    if input.x and input.x ~= 0 then e.steps = e.steps + 1 end
    e.x = e.x + (input.x or 0) * e.speed * dt
    e.y = e.y + (input.y or 0) * e.speed * dt
  end,
}
